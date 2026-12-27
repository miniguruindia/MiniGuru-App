"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
const videoCode_1 = require("../../utils/videoCode");
const prismaClient_1 = __importDefault(require("../../utils/prismaClient"));
const error_1 = require("../../utils/error");
class ProjectService {
    constructor() {
        this.includeConditions = {
            category: {
                select: { name: true },
            },
            user: {
                select: { name: true },
            },
            comments: {
                select: {
                    content: true,
                    commentedBy: {
                        select: {
                            name: true,
                            id: true,
                        }
                    }
                }
            }
        };
    }
    async create(userId, projectData) {
        const { title, description, startDate, endDate, materials, categoryName, thumbnailPath, videoUrl, collaborators, challengeId, 
        // AI first-pass video review result (optional — undefined when the
        // review was never run, e.g. GEMINI_API_KEY not configured).
        aiVerdict, aiReason, aiConfidence, aiReviewedAt, desiredPrivacyStatus, planId, planSketch, planSketchPath, uploadKey, feeling, hoursTaken, wentWrong, inspiredByCode, inspiredByKind, inspiredByUserId, 
        // YouTube's own reported status (Sept 2026) — a best-effort snapshot
        // taken right after upload in createProject. See checkVideoStatus()
        // in youtubeUploadService.js. Undefined when the check itself failed
        // or was skipped (e.g. YouTube service unavailable) — never blocks
        // project creation either way.
        youtubeUploadStatus, youtubeStatusReason, youtubeRegionsBlocked, youtubeStatusCheckedAt, } = projectData;
        const category = await prismaClient_1.default.projectCategory.findUnique({
            where: { name: categoryName },
        });
        if (!category)
            throw new error_1.NotFoundError("Category not found");
        const enrichedMaterials = await this.addNameToMaterials(materials);
        return await prismaClient_1.default.project.create({
            data: {
                title,
                description,
                startDate: new Date(startDate),
                endDate: new Date(endDate),
                thumbnail: thumbnailPath,
                video: { url: videoUrl },
                materials: enrichedMaterials,
                userId,
                categoryId: category.id,
                collaborators: collaborators && collaborators.length > 0 ? collaborators : undefined,
                challengeId: challengeId ?? undefined,
                aiVerdict: aiVerdict ?? undefined,
                aiReason: aiReason ?? undefined,
                aiConfidence: typeof aiConfidence === "number" ? aiConfidence : undefined,
                aiReviewedAt: aiReviewedAt ?? undefined,
                desiredPrivacyStatus: ["PUBLIC", "UNLISTED", "PRIVATE"].includes(desiredPrivacyStatus) ? desiredPrivacyStatus : "PUBLIC",
                ...(planId ? { planId, planCreatedAt: (await prismaClient_1.default.planSheet.findFirst({ where: { code: planId }, select: { createdAt: true } }).catch(() => null))?.createdAt ?? undefined } : {}),
                ...(planSketch ? { planSketch } : {}),
                ...(planSketchPath ? { planSketchPath } : {}),
                ...(uploadKey ? { uploadKey } : {}),
                ...(inspiredByCode ? { inspiredByCode, inspiredByKind, inspiredByUserId } : {}),
                ...(feeling || hoursTaken || wentWrong ? { feeling, hoursTaken, wentWrong } : {}),
                ...{ videoCode: await (0, videoCode_1.newVideoCode)() },
                youtubeUploadStatus: youtubeUploadStatus ?? undefined,
                youtubeStatusReason: youtubeStatusReason ?? undefined,
                youtubeRegionsBlocked: typeof youtubeRegionsBlocked === "number" ? youtubeRegionsBlocked : undefined,
                youtubeStatusCheckedAt: youtubeStatusCheckedAt ?? undefined,
            },
        });
    }
    async update(userId, id, projectData) {
        const { title, description, startDate, endDate, materials, categoryName, thumbnailPath, videoUrl, collaborators, // admin-only field — see adminUpdateProject in projectController.ts
        // Sept 2026 — video-replacement support. When a video is replaced,
        // the controller passes ALL of these together so the reset happens
        // atomically with the new video, never as a separate follow-up call:
        status, // 'pending' on any video replacement — see controller
        aiVerdict, aiReason, aiConfidence, aiReviewedAt, desiredPrivacyStatus, 
        // YouTube's own reported status (Sept 2026) — see create() above and
        // checkVideoStatus() in youtubeUploadService.js. On a video
        // replacement, callers pass explicit nulls here (the old video's
        // status no longer applies to the new file) alongside a fresh
        // post-upload snapshot, same "reset then re-fill" pattern already
        // used for aiVerdict/aiReason/aiConfidence above.
        youtubeUploadStatus, youtubeStatusReason, youtubeRegionsBlocked, youtubeStatusCheckedAt, 
        // Admin's rejection note — callers pass explicit nulls here on a
        // fresh video replacement (see projectController.ts resetFields),
        // same "reset then re-fill if needed" pattern as the youtube fields.
        rejectionReason, rejectionAt, } = projectData;
        let category;
        if (categoryName) {
            category = await prismaClient_1.default.projectCategory.findUnique({
                where: { name: categoryName },
            });
            if (!category)
                throw new error_1.NotFoundError("Category not found");
        }
        // On an edit, a self-written item keeps the name and Goins it was saved with.
        // Values sent by the caller are ignored.
        let enrichedMaterials;
        if (materials) {
            const current = await prismaClient_1.default.project.findUnique({ where: { id }, select: { materials: true } });
            const own = new Map((current?.materials || []).filter((m) => m.customGoins).map((m) => [m.productId, m]));
            const named = await this.addNameToMaterials(materials.map((m) => ({ productId: m.productId, quantity: m.quantity })));
            enrichedMaterials = named.map((m) => {
                const kept = own.get(m.productId);
                return kept
                    ? { ...m, name: kept.name, customGoins: kept.customGoins, quantity: Math.min(10, m.quantity) }
                    : m;
            });
        }
        // BUGFIX (Sept 2026): this used to filter only by `id` — ANY
        // authenticated user could edit ANY other user's project by guessing
        // its id. `userId` is now part of the where clause too, so a mismatch
        // fails exactly like a genuinely missing project (never confirms
        // whether the id exists for someone else, which is the right call —
        // no need to leak that). Callers must pass the real owning userId:
        // updateProject resolves it the same way createProject does (child's
        // own id during a mentor's PIN session), adminUpdateProject already
        // fetches and passes the real project.userId, not the admin's own id.
        try {
            return await prismaClient_1.default.project.update({
                where: { id, userId },
                data: {
                    title,
                    description,
                    startDate: startDate ? new Date(startDate) : undefined,
                    endDate: endDate ? new Date(endDate) : undefined,
                    // Guard against wiping the existing thumbnail: only ever write a
                    // new value when one was genuinely provided. This used to receive
                    // "" on every edit that didn't touch the thumbnail, silently
                    // deleting it — undefined here means "leave field untouched" to
                    // Prisma, "" would have meant "set it to blank".
                    thumbnail: thumbnailPath || undefined,
                    video: videoUrl ? { url: videoUrl } : undefined,
                    materials: enrichedMaterials,
                    categoryId: category?.id,
                    // undefined = leave untouched; an actual array (even []) replaces
                    // it wholesale — matches how title/description already behave.
                    collaborators: collaborators !== undefined ? collaborators : undefined,
                    status: status || undefined,
                    aiVerdict: aiVerdict !== undefined ? aiVerdict : undefined,
                    aiReason: aiReason !== undefined ? aiReason : undefined,
                    aiConfidence: typeof aiConfidence === "number" ? aiConfidence : undefined,
                    aiReviewedAt: aiReviewedAt || undefined,
                    desiredPrivacyStatus: desiredPrivacyStatus && ["PUBLIC", "UNLISTED", "PRIVATE"].includes(desiredPrivacyStatus)
                        ? desiredPrivacyStatus
                        : undefined,
                    youtubeUploadStatus: youtubeUploadStatus !== undefined ? youtubeUploadStatus : undefined,
                    youtubeStatusReason: youtubeStatusReason !== undefined ? youtubeStatusReason : undefined,
                    youtubeRegionsBlocked: youtubeRegionsBlocked !== undefined ? youtubeRegionsBlocked : undefined,
                    youtubeStatusCheckedAt: youtubeStatusCheckedAt !== undefined ? youtubeStatusCheckedAt : undefined,
                    rejectionReason: rejectionReason !== undefined ? rejectionReason : undefined,
                    rejectionAt: rejectionAt !== undefined ? rejectionAt : undefined,
                },
            });
        }
        catch (err) {
            // Prisma throws P2025 ("record to update not found") for a
            // where-clause mismatch — exactly what a wrong-owner attempt or a
            // genuinely missing id both look like from here.
            if (err?.code === "P2025")
                throw new error_1.NotFoundError("Project not found");
            throw err;
        }
    }
    async getById(userId, id) {
        const project = await prismaClient_1.default.project.findUnique({
            where: { id },
            include: this.includeConditions,
        });
        if (!project)
            throw new error_1.NotFoundError("Project not found");
        return project;
    }
    async getAllForUser(userId) {
        return await prismaClient_1.default.project.findMany({
            where: { userId },
            include: this.includeConditions,
        });
    }
    async getAll(page, limit) {
        const projects = await prismaClient_1.default.project.findMany({
            skip: (page - 1) * limit,
            take: limit,
            orderBy: { createdAt: "desc" },
            include: this.includeConditions,
        });
        const totalProjects = await prismaClient_1.default.project.count();
        return { projects, totalProjects };
    }
    async addNameToMaterials(materials) {
        // BUGFIX: same root cause as the material refund bug in
        // videoApprovalController.ts — this used to query prisma.product (the
        // dead own-shop model), so material.name has likely been undefined on
        // every project ever created, even though a real name always existed
        // in the Material catalog under this same id.
        const materialIds = materials.map((material) => material.productId);
        const materialRecords = await prismaClient_1.default.material.findMany({
            where: { id: { in: materialIds } },
            select: { id: true, name: true },
        });
        const nameMap = new Map(materialRecords.map((m) => [m.id, m.name]));
        return materials.map((material) => ({
            productId: material.productId, // field name kept for schema compatibility
            quantity: material.quantity,
            name: material.customGoins ? material.name : nameMap.get(material.productId),
            ...(material.customGoins ? { customGoins: material.customGoins } : {}),
        }));
    }
    async deleteById(projectId) {
        await prismaClient_1.default.project.delete({
            where: { id: projectId },
        });
    }
}
exports.default = ProjectService;
