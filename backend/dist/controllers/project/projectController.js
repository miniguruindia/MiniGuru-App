"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.getInspirationStats = exports.searchCollaborators = exports.findCollaborator = exports.deleteProjectByID = exports.getPublishedVideoFeed = exports.getAllProjects = exports.getAllProjectsForUser = exports.getProjectById = exports.adminUpdateProject = exports.updateProject = exports.requestUploadUrl = exports.createProject = void 0;
const projectMaterials_1 = require("../../utils/projectMaterials");
const sketchStore_1 = require("../../services/sketchStore");
const fs_1 = __importDefault(require("fs"));
const prismaClient_1 = __importDefault(require("../../utils/prismaClient"));
const project_1 = __importDefault(require("../../services/project/project"));
const error_1 = require("../../utils/error");
const logger_1 = __importDefault(require("../../logger"));
const aiVideoReviewService_1 = require("../../services/aiVideoReviewService");
const videoApprovalController_1 = require("../admin/videoApprovalController");
const notificationService_1 = require("../../services/notificationService");
const youtubeDescriptionService_1 = require("../../services/youtubeDescriptionService");
const inspirationService_1 = require("../../services/inspirationService");
const firebaseStorageService_1 = require("../../services/firebaseStorageService");
// ✅ Import YouTube upload service (optional)
let uploadToYouTube = null;
let setVideoPublic = null;
let deleteVideo = null;
let checkVideoStatus = null;
try {
    const youtubeService = require("../../services/youtubeUploadService");
    uploadToYouTube = youtubeService.uploadToYouTube;
    setVideoPublic = youtubeService.setVideoPublic;
    deleteVideo = youtubeService.deleteVideo;
    checkVideoStatus = youtubeService.checkVideoStatus;
    logger_1.default.info('YouTube service loaded in project controller');
}
catch (error) {
    logger_1.default.warn({ error: error.message }, 'YouTube service not available in project controller - YouTube features will be disabled');
}
const projectService = new project_1.default();
// ── Repeat-upload guard (Nov 2026) ──────────────────────────────────────
// The app sends a unique "uploadKey" with every upload. If the same key
// arrives again (a repeated tap, or a retry after a slow connection while the
// first request is still finishing) we return the FIRST project instead of
// sending a second video to YouTube. Requests without a key work as before.
const uploadsInFlight = new Map();
const createProject = async (req, res) => {
    const userId = req.user?.userId;
    const rawKey = req.body?.uploadKey;
    const key = typeof rawKey === "string" && /^[A-Za-z0-9_-]{8,64}$/.test(rawKey) ? rawKey : undefined;
    if (!userId || !key)
        return createProjectInner(req, res);
    const owner = req.subject?.isChild && req.subject.linkedUserId ? req.subject.linkedUserId : userId;
    const flightKey = `${owner}:${key}`;
    for (;;) {
        try {
            const running = uploadsInFlight.get(flightKey);
            if (running)
                await running;
            const existing = await prismaClient_1.default.project.findFirst({ where: { userId: owner, uploadKey: key } });
            if (existing) {
                logger_1.default.info(`Repeat upload request (key ${key}) — returning the first project ${existing.id}`);
                return res.status(201).json(existing);
            }
        }
        catch (guardError) {
            logger_1.default.warn(`Repeat-upload check failed (continuing normally): ${guardError.message}`);
        }
        if (!uploadsInFlight.has(flightKey))
            break;
    }
    let done = () => { };
    uploadsInFlight.set(flightKey, new Promise((resolve) => { done = resolve; }));
    try {
        return await createProjectInner(req, res);
    }
    finally {
        uploadsInFlight.delete(flightKey);
        done();
    }
};
exports.createProject = createProject;
const createProjectInner = async (req, res) => {
    const userId = req.user?.userId;
    if (!userId)
        return res.status(401).json({ error: "Unauthorized" });
    // ── Child session awareness ─────────────────────────────────────────
    // req.subject is set by resolveSubject (wired into this route). When a
    // mentor is inside a child's PIN session, req.subject.isChild is true and
    // the project (and its eventual Goins on approval) must be attributed to
    // the CHILD's own account — req.subject.linkedUserId — not the mentor's
    // JWT-holding userId above. Project.userId is a foreign key to User, and
    // every child has an independent User login via ChildProfile.linkedUserId
    // (see resolveSubject.ts), so that's the correct id to use here.
    //
    // If somehow no PIN session is active (or resolveSubject wasn't run —
    // defensive fallback), ownerUserId is just the normal logged-in user,
    // identical to the old behaviour.
    let ownerUserId = userId;
    if (req.subject?.isChild) {
        if (!req.subject.linkedUserId) {
            // A legacy/incompletely-provisioned ChildProfile with no independent
            // login yet. Fail loudly rather than silently crediting the mentor —
            // losing Goins into the wrong account is worse than a clear error.
            return res.status(400).json({
                error: "This child profile doesn't have an independent login set up yet, " +
                    "so their project can't be attributed correctly. Ask an admin to " +
                    "complete the child's account setup (linkedUserId) before uploading.",
            });
        }
        ownerUserId = req.subject.linkedUserId;
    }
    const { title, description, startDate, endDate, materials, categoryName, collaboratorIds, videoStoragePath, thumbnailStoragePath, challengeId, desiredPrivacyStatus, planId, planSketch, feeling, hoursTaken, wentWrong, } = req.body;
    if (!title || !description || !startDate || !endDate || !materials || !categoryName) {
        return res.status(400).json({ error: "All fields are required" });
    }
    if (!videoStoragePath) {
        return res.status(400).json({ error: "Video is required" });
    }
    // ── Shared/group projects — collaborators (optional) ────────────────
    // Collaborators can ONLY be set here, at upload time. There is no
    // endpoint to add one after the Project exists — this is intentional
    // (confirmed product decision: planning-only, instant-add, equal split).
    let collaborators = [];
    if (collaboratorIds) {
        let parsedIds = [];
        try {
            parsedIds = typeof collaboratorIds === "string"
                ? JSON.parse(collaboratorIds)
                : collaboratorIds;
            if (!Array.isArray(parsedIds))
                parsedIds = [];
        }
        catch {
            parsedIds = [];
        }
        // de-dupe, drop the owner if they somehow added themselves
        parsedIds = [...new Set(parsedIds)].filter((cid) => cid !== ownerUserId);
        if (parsedIds.length > 0) {
            try {
                const collaboratorUsers = await prismaClient_1.default.user.findMany({
                    where: { id: { in: parsedIds } },
                    select: { id: true, name: true },
                });
                collaborators = collaboratorUsers.map((u) => ({ userId: u.id, name: u.name }));
            }
            catch (collabError) {
                // Non-fatal — an upload should never hang or fail just because the
                // collaborator lookup had a hiccup. Proceed as a solo project.
                logger_1.default.warn(`Collaborator lookup failed, proceeding without them: ${collabError.message}`);
                collaborators = [];
            }
        }
    }
    // STEAM Challenge join (optional). A child can pick a challenge while
    // planning. Must be APPROVED and not yet ended - anything else is
    // silently ignored (fail-open, same philosophy as the collaborator
    // lookup below): an upload should never fail just because a challenge
    // reference went stale while the child was building. Bonus Goins for
    // this are awarded later, on admin approval - see
    // publishAndAwardProject() in videoApprovalController.ts.
    let validChallengeId;
    if (challengeId && typeof challengeId === "string") {
        try {
            const challenge = await prismaClient_1.default.challenge.findUnique({ where: { id: challengeId } });
            if (challenge && challenge.status === "APPROVED" && challenge.endDate >= new Date()) {
                validChallengeId = challenge.id;
                // Reflect real interest immediately, independent of approval timing.
                await prismaClient_1.default.challenge.update({
                    where: { id: challenge.id },
                    data: { participants: { increment: 1 } },
                }).catch(() => { });
            }
        }
        catch (challengeError) {
            logger_1.default.warn(`Challenge lookup failed, proceeding without it: ${challengeError.message}`);
        }
    }
    let parsedMaterials = [];
    try {
        if (typeof materials === "string") {
            parsedMaterials = JSON.parse(materials);
            if (!Array.isArray(parsedMaterials)) {
                return res.status(400).json({ error: "Materials must be an array" });
            }
        }
        else if (Array.isArray(materials)) {
            parsedMaterials = materials;
        }
        else {
            return res.status(400).json({ error: "Invalid materials format" });
        }
    }
    catch (error) {
        logger_1.default.error(error);
        return res.status(400).json({ error: "Invalid materials format" });
    }
    // The app sends productId; the lines below used to read m.id, so nothing was
    // ever charged. normalizeMaterials accepts both and handles self-written items.
    parsedMaterials = (0, projectMaterials_1.normalizeMaterials)(parsedMaterials);
    // ── Video arrives via Firebase Storage now, not the request body ─────
    // Cloud Run enforces a hard, non-configurable 32MB limit on incoming
    // request bodies — real videos routinely exceed that (confirmed via a
    // real 413 response). The Flutter app now uploads the video (and
    // optional thumbnail) DIRECTLY to Firebase Storage first (see
    // requestUploadUrl below), completely bypassing that limit, then sends
    // us just this small JSON request with the storage path(s). We download
    // the video here, server-to-server — Cloud Run's body-size limit only
    // applies to requests INTO Cloud Run from outside, not to Cloud Run's
    // own outbound calls, so this direction is unaffected.
    let localVideoPath;
    try {
        localVideoPath = await (0, firebaseStorageService_1.downloadToTempFile)(videoStoragePath);
    }
    catch (downloadError) {
        logger_1.default.error(`Failed to download video from storage: ${downloadError.message}`);
        return res.status(500).json({ error: "Could not retrieve the uploaded video. Please try again." });
    }
    // The thumbnail is just referenced by its already-public Firebase
    // Storage URL — no need to re-download or re-host it locally (which was
    // also, incidentally, subject to the same "Cloud Run disk writes count
    // as container RAM" gotcha as the old video path — this fixes that too).
    const thumbnailPath = thumbnailStoragePath ? (0, firebaseStorageService_1.publicUrlFor)(thumbnailStoragePath) : "";
    // ── AI first-pass video review ──────────────────────────────────────
    // MUST run here, BEFORE uploadToYouTube() below — youtubeUploadService.js
    // deletes the local video file (fs.unlinkSync) immediately after its
    // upload call, win or lose. reviewVideoFile() is documented to never
    // throw (any failure resolves to UNSURE) — but this outer try/catch is a
    // belt-and-suspenders guarantee: NOTHING in this handler may hang the
    // request without a response, since that's exactly what happened before
    // (the browser reports the resulting timeout as a false "CORS" error).
    let aiReview;
    try {
        aiReview = await (0, aiVideoReviewService_1.reviewVideoFile)(localVideoPath, "video/mp4");
    }
    catch (aiError) {
        logger_1.default.error(`AI review threw unexpectedly (should never happen): ${aiError.message}`);
        aiReview = { verdict: "UNSURE", reason: "AI review failed unexpectedly — needs human review.", confidence: 0 };
    }
    const aiReviewedAt = new Date();
    logger_1.default.info(`AI review for "${title}": ${aiReview.verdict} (confidence ${aiReview.confidence}) — ${aiReview.reason}`);
    // ✅ Upload video to YouTube as UNLISTED (optional - falls back to local if unavailable)
    // NOTE: this always runs regardless of the AI verdict above. Cloud Run's
    // local disk is ephemeral (containers restart on their own) — a video
    // flagged by AI but never uploaded to YouTube could simply vanish before
    // a human ever reviews it. The AI verdict decides what happens *after*
    // the upload, not whether the upload happens at all.
    // Pull real material names from the catalog for the same items the
    // child picked in the planning form, and append them to the YouTube
    // description — so someone watching on YouTube itself (not just inside
    // the app) can see what materials the project used. Never blocks the
    // upload if this lookup fails for any reason.
    const howItWent = (0, youtubeDescriptionService_1.cleanHowItWent)(feeling, hoursTaken, wentWrong);
    let materialLines = [];
    if (parsedMaterials.length > 0) {
        try {
            const materialIds = parsedMaterials.map((m) => m.productId);
            const materialRecords = await prismaClient_1.default.material.findMany({
                where: { id: { in: materialIds } },
                select: { id: true, name: true },
            });
            const nameMap = new Map(materialRecords.map((m) => [m.id, m.name]));
            const lines = parsedMaterials
                .map((m) => {
                const name = m.name || nameMap.get(m.productId);
                if (!name)
                    return null; // skip anything we can't resolve a name for
                return `• ${name}${m.quantity > 1 ? ` x${m.quantity}` : ""}`;
            })
                .filter(Boolean);
            materialLines = lines;
        }
        catch (matError) {
            logger_1.default.warn({ matError }, "⚠️ Could not enrich YouTube description with materials — continuing without it");
        }
    }
    const validPlanId = typeof planId === "string" && /^MG-[A-Z]{1,6}-[A-Z]{1,3}-\d{4,}$/.test(planId) ? planId : undefined;
    const youtubeDescription = (0, youtubeDescriptionService_1.buildYoutubeDescription)({
        description: description || "",
        materialLines,
        category: categoryName,
        planId: validPlanId,
        how: howItWent,
    });
    let videoUrl = "";
    // YouTube's own reported status snapshot (Sept 2026) — see
    // checkVideoStatus() in youtubeUploadService.js. Populated best-effort
    // right after upload, below. Note Content ID matching is not instant —
    // this first snapshot is usually clean; the meaningful re-check happens
    // automatically right before admin approval (publishAndAwardProject),
    // and admin can also trigger a fresh check on demand from the queue.
    let ytStatus = {};
    if (uploadToYouTube) {
        try {
            logger_1.default.info(`📤 Uploading video to YouTube for project: "${title}"`);
            const result = await uploadToYouTube(localVideoPath, {
                title: title,
                description: youtubeDescription,
                tags: (0, youtubeDescriptionService_1.youtubeTagsFor)(categoryName),
            });
            videoUrl = result.url; // e.g. https://www.youtube.com/watch?v=ABC123
            logger_1.default.info(`✅ YouTube upload successful. Video ID: ${result.videoId}`);
            if (checkVideoStatus) {
                try {
                    ytStatus = await checkVideoStatus(result.videoId);
                }
                catch (statusError) {
                    // Never fatal — a project with no status snapshot yet just shows
                    // "—" in admin until the next check (auto, on approval, or manual).
                    logger_1.default.warn(`Could not fetch initial YouTube status: ${statusError.message}`);
                }
            }
        }
        catch (error) {
            logger_1.default.error(`❌ YouTube upload failed: ${error.message}`);
            return res.status(500).json({
                error: "Failed to upload video to YouTube. Please try again.",
            });
        }
    }
    else {
        logger_1.default.warn('YouTube service not available, skipping video upload');
        // For now, we'll store an empty videoUrl - this might need to be handled differently
        // depending on how the frontend expects to handle videos without YouTube
        videoUrl = ""; // Or you could return an error here
    }
    // The Firebase Storage copy of the VIDEO was only ever a staging area to
    // get it past Cloud Run's request-size limit — not needed once YouTube
    // has it. Deliberately NOT deleting the thumbnail: its Firebase Storage
    // URL IS the permanent thumbnail reference stored on the project.
    (0, firebaseStorageService_1.deleteFromStorage)(videoStoragePath).catch(() => { });
    try {
        const project = await projectService.create(ownerUserId, {
            title,
            description,
            startDate,
            endDate,
            materials: parsedMaterials,
            categoryName,
            thumbnailPath,
            videoUrl, // ✅ Now a YouTube URL, stored in project.video.url
            collaborators,
            challengeId: validChallengeId,
            aiVerdict: aiReview.verdict,
            aiReason: aiReview.reason,
            aiConfidence: aiReview.confidence,
            aiReviewedAt,
            desiredPrivacyStatus: ['PUBLIC', 'UNLISTED', 'PRIVATE'].includes(desiredPrivacyStatus) ? desiredPrivacyStatus : 'PUBLIC',
            uploadKey: typeof req.body.uploadKey === "string" && /^[A-Za-z0-9_-]{8,64}$/.test(req.body.uploadKey) ? req.body.uploadKey : undefined,
            ...(await (0, sketchStore_1.sketchFields)(typeof planSketch === 'string' && planSketch.length < 600000 && /^[A-Za-z0-9+/=]+$/.test(planSketch) ? planSketch : undefined)),
            ...howItWent,
            ...(await (0, inspirationService_1.findInspiration)(description, ownerUserId)),
            planId: typeof planId === 'string' && /^MG-[A-Z]{1,6}-[A-Z]{1,3}-\d{4,}$/.test(planId) ? planId : undefined,
            youtubeUploadStatus: ytStatus.uploadStatus,
            youtubeStatusReason: ytStatus.statusReason,
            youtubeRegionsBlocked: ytStatus.regionsBlocked,
            youtubeStatusCheckedAt: ytStatus.checkedAt,
        });
        // ── Material Goins cost (Aug 2026 — Rule 25 reversal, confirmed) ────
        // Deduction happens HERE, once, at upload — not live during planning.
        // Drafts are local-only (SQLite) until this exact moment, so there is
        // no earlier reliable server round-trip to hook a "live" deduction
        // into. If this takes the balance negative, an already-resolved audit
        // record is logged (MATERIAL_OVERSPEND, status APPROVED, decidedByRole
        // 'AUTO') — never blocks the upload, never requires a manual admin
        // click. Approving a MATERIAL_OVERSPEND record never credits Goins
        // (see goinsTopupRoutes.ts) — the debt is real and is repaid by
        // earning more Goins normally, exactly as confirmed: "balance can go
        // negative (debt) until they earn it back."
        if (parsedMaterials.length > 0) {
            try {
                const materialIds = parsedMaterials.map((m) => m.productId);
                const materialRecords = await prismaClient_1.default.material.findMany({
                    where: { id: { in: materialIds } },
                    select: { id: true, goinsPrice: true },
                });
                const priceMap = new Map(materialRecords.map((m) => [m.id, m.goinsPrice]));
                const totalCost = parsedMaterials.reduce((sum, m) => sum + Number(m.customGoins ?? priceMap.get(m.productId) ?? 0) * m.quantity, 0);
                if (totalCost > 0) {
                    // Remember what was spent so the project page can show it (Oct 2026).
                    await prismaClient_1.default.project
                        .update({ where: { id: project.id }, data: { goinsSpent: totalCost } })
                        .catch(() => { });
                    // BUGFIX (Aug 2026): this used to charge the FULL material cost
                    // to the owner alone, even when the project had real collaborators
                    // — inconsistent with publishAndAwardProject's approval-time award,
                    // which has always split equally across owner + collaborators.
                    // Now mirrors that exact pattern (same helper logic, just for a
                    // debit instead of a credit): equal split, owner absorbs any
                    // rounding remainder, each recipient gets their own independent
                    // overspend audit record if their own balance goes negative.
                    const recipientIds = [project.userId, ...collaborators.map((c) => c.userId)];
                    const shareEach = Math.floor(totalCost / recipientIds.length);
                    const remainder = totalCost - shareEach * recipientIds.length;
                    for (let i = 0; i < recipientIds.length; i++) {
                        const recipientId = recipientIds[i];
                        const share = i === 0 ? shareEach + remainder : shareEach; // owner (index 0) absorbs remainder
                        if (share <= 0)
                            continue;
                        const recipient = await prismaClient_1.default.user.findUnique({ where: { id: recipientId }, select: { score: true, name: true } });
                        const newBalance = (recipient?.score ?? 0) - share;
                        await prismaClient_1.default.user.update({
                            where: { id: recipientId },
                            data: {
                                score: { decrement: share },
                                scoreHistory: {
                                    push: {
                                        time: new Date(),
                                        updatedScore: -share,
                                        reason: recipientIds.length > 1
                                            ? `"${title}" materials (split ${recipientIds.length} ways): -${share} Goins`
                                            : `"${title}" materials: -${share} Goins`,
                                    },
                                },
                            },
                        });
                        if (newBalance < 0) {
                            await prismaClient_1.default.goinTopUpRequest.create({
                                data: {
                                    requesterId: recipientId,
                                    requesterName: recipient?.name ?? "Unknown",
                                    amount: Math.abs(newBalance),
                                    reason: `Materials for "${title}" cost more than the available balance.`,
                                    projectDraftContext: project.id,
                                    requestType: "MATERIAL_OVERSPEND",
                                    status: "APPROVED",
                                    decidedByRole: "AUTO",
                                    decidedAt: new Date(),
                                },
                            });
                            logger_1.default.info(`💸 Project ${project.id} pushed ${recipient?.name} to a Goins deficit of ${Math.abs(newBalance)} — logged, upload proceeded.`);
                        }
                    }
                }
            }
            catch (goinsError) {
                logger_1.default.error({ goinsError }, "⚠️ Material Goins deduction failed — upload proceeded anyway, balance may be stale");
            }
        }
        // videoApprovalController.ts) — never at upload time. Previously this
        // line awarded +100 Goins immediately on upload, which double-paid
        // every child (once here, again on approval) and paid out even for
        // videos that were later rejected. Removed — do not re-add.
        // ── The AI verdict is ADVISORY ONLY — never publishes anything ─────
        // Every video, regardless of AI confidence, sits in 'pending' with its
        // AI verdict/reason/confidence shown as a badge on admin.miniguru.in/
        // videos until a human admin explicitly clicks Approve or Reject.
        //
        // This used to auto-publish on a high-confidence APPROVE (>= 0.85) via
        // publishAndAwardProject() directly from here — removed (Sept 2026)
        // after a video went live without ever being seen by an admin. AI
        // review still runs, still guides the admin's decision via the badge,
        // but a project's status can now ONLY become 'published' through the
        // admin-authenticated POST /admin/projects/:id/approve route (see
        // videoApprovalController.ts's approveProject / authorizeAdmin
        // middleware) — there is deliberately no other code path to it.
        if (aiReview.verdict === "APPROVE" || aiReview.verdict === "UNSURE") {
            try {
                // In-app notification only (not email) — admin already sees this
                // project with its AI badge in the pending queue; this just makes
                // sure a confident APPROVE or a genuine UNSURE doesn't sit
                // unnoticed, without adding to the email quota.
                await (0, notificationService_1.notifyAllAdmins)({
                    type: aiReview.verdict === "APPROVE" ? "ai_review_approve" : "ai_review_unsure",
                    emoji: aiReview.verdict === "APPROVE" ? "✅" : "🤔",
                    message: aiReview.verdict === "APPROVE"
                        ? `AI review APPROVE on "${title}" (confidence ${aiReview.confidence}) — ready for your final approval.`
                        : `AI review UNSURE on "${title}" — ${aiReview.reason}`,
                    link: "/videos",
                });
            }
            catch (notifyError) {
                // Non-fatal — the project still sits correctly in the pending
                // queue with its AI badge even if this in-app notification fails.
                logger_1.default.warn(`Failed to create AI-review admin notification (non-fatal): ${notifyError.message}`);
            }
        }
        // REJECT: video stays uploaded (Unlisted) and project stays 'pending' —
        // admin sees a red badge with the AI's reason and has final say, same
        // as always.
        res.status(201).json(project);
    }
    catch (error) {
        if (error instanceof error_1.NotFoundError) {
            return res.status(404).json({ error: error.message });
        }
        logger_1.default.error(error);
        res.status(500).json({ error: error.message });
    }
};
// POST /project/request-upload-url — generates a short-lived signed URL the
// client can PUT a video or thumbnail to DIRECTLY, bypassing Cloud Run's
// hard 32MB request body limit entirely for the actual file bytes.
const requestUploadUrl = async (req, res) => {
    const userId = req.user?.userId;
    if (!userId)
        return res.status(401).json({ error: "Unauthorized" });
    const { filename, contentType, kind } = req.body;
    if (!filename || !contentType || !kind) {
        return res.status(400).json({ error: "filename, contentType, and kind are required" });
    }
    if (kind !== "video" && kind !== "thumbnail") {
        return res.status(400).json({ error: "kind must be 'video' or 'thumbnail'" });
    }
    try {
        const folder = kind === "video" ? "temp-videos" : "project-thumbnails";
        const { uploadUrl, storagePath } = await (0, firebaseStorageService_1.generateUploadUrl)(folder, userId, filename, contentType);
        res.json({ uploadUrl, storagePath });
    }
    catch (error) {
        logger_1.default.error(`Failed to generate upload URL: ${error.message}`);
        res.status(500).json({ error: "Could not prepare upload. Please try again." });
    }
};
exports.requestUploadUrl = requestUploadUrl;
const updateProject = async (req, res) => {
    const userId = req.user?.userId;
    if (!userId)
        return res.status(401).json({ error: "Unauthorized" });
    // Same child-session resolution createProject uses — during a mentor's
    // PIN session, req.subject.linkedUserId is the child's own real login
    // id, which is what must own (and now, thanks to the ownership-check
    // fix in projectService.update(), must MATCH to be allowed to edit) the
    // project — not the mentor's own JWT id.
    let ownerUserId = userId;
    if (req.subject?.isChild) {
        if (!req.subject.linkedUserId) {
            return res.status(400).json({
                error: "This child profile has no independent login yet — ask an admin to create one before editing projects for this child.",
            });
        }
        ownerUserId = req.subject.linkedUserId;
    }
    const { id } = req.params;
    const { title, description, startDate, endDate, materials, categoryName, thumbnailStoragePath, videoStoragePath, // Firebase Storage path — same signed-upload flow as createProject/request-upload-url
    desiredPrivacyStatus, // optional — only changed if the child explicitly picks a new one
     } = req.body;
    const thumbnailPath = thumbnailStoragePath
        ? (0, firebaseStorageService_1.publicUrlFor)(thumbnailStoragePath)
        : undefined;
    // A school / mentor / parent may replace the video (and nothing else) on
    // their own linked student's project, without opening a PIN session.
    const videoOnly = !!videoStoragePath && Object.keys(req.body).every((k) => k === "videoStoragePath");
    if (videoOnly && !req.subject?.isChild) {
        const target = await prismaClient_1.default.project
            .findUnique({ where: { id }, select: { userId: true } })
            .catch(() => null);
        if (target && target.userId !== userId) {
            const myStudent = await prismaClient_1.default.childProfile.findFirst({
                where: { guardianId: userId, linkedUserId: target.userId, isActive: true },
                select: { id: true },
            });
            if (myStudent)
                ownerUserId = target.userId;
        }
    }
    // ── Video replacement (Sept 2026) ───────────────────────────────────
    // Product decision: replacing the video on ANY project — regardless of
    // its current status — always resets it to 'pending' with a fresh AI
    // review, and NEVER auto-publishes even on a high-confidence APPROVE
    // (same rule the Sept 17 fix applied to first-time uploads). Everything
    // else about the project (title, description, materials, category,
    // collaborators, challenge) carries over untouched — only the video and
    // its review state change. This closes the same "video went live
    // without review" class of gap the Sept 17 fix addressed for new
    // uploads — replacing a video is functionally a fresh submission and
    // must go through the exact same gate.
    let newVideoUrl;
    let resetFields = {};
    if (videoStoragePath) {
        const existing = await prismaClient_1.default.project.findUnique({
            where: { id },
            select: { userId: true, title: true, description: true, video: true, status: true },
        });
        if (!existing || existing.userId !== ownerUserId) {
            return res.status(404).json({ error: "Project not found" });
        }
        let localVideoPath;
        try {
            localVideoPath = await (0, firebaseStorageService_1.downloadToTempFile)(videoStoragePath);
        }
        catch (downloadError) {
            logger_1.default.error(`Failed to download replacement video from storage: ${downloadError.message}`);
            return res.status(500).json({ error: "Could not retrieve the uploaded video. Please try again." });
        }
        let aiReview;
        try {
            aiReview = await (0, aiVideoReviewService_1.reviewVideoFile)(localVideoPath, "video/mp4");
        }
        catch (aiError) {
            logger_1.default.error(`AI review threw unexpectedly on video replacement: ${aiError.message}`);
            aiReview = { verdict: "UNSURE", reason: "AI review failed unexpectedly — needs human review.", confidence: 0 };
        }
        const aiReviewedAt = new Date();
        // Fresh YouTube status for the NEW video — the old video's snapshot
        // must not linger on the project once it's been replaced. Defaults to
        // nulls (explicit reset) below; overwritten if the check succeeds.
        let newYtStatus = {
            uploadStatus: null, statusReason: null, regionsBlocked: null, checkedAt: null,
        };
        try {
            if (uploadToYouTube) {
                const composed = await composeProjectYoutubeDescription(id, { description: description !== undefined ? description : undefined });
                const result = await uploadToYouTube(localVideoPath, {
                    title: title !== undefined ? title : existing.title,
                    description: composed?.description ?? (description !== undefined ? description : (existing.description || "")),
                    tags: composed?.tags ?? ["MiniGuru", "STEM", "Education", "India"],
                });
                newVideoUrl = result?.url;
                if (checkVideoStatus && result?.videoId) {
                    try {
                        newYtStatus = await checkVideoStatus(result.videoId);
                    }
                    catch (statusError) {
                        logger_1.default.warn(`Could not fetch YouTube status for replacement video: ${statusError.message}`);
                    }
                }
                // Old video is being fully replaced — clean it up on YouTube too,
                // same helper the admin-side replacement and rejectProject both
                // already use in production.
                const oldVideoUrl = existing.video?.url;
                if (oldVideoUrl && deleteVideo) {
                    await deleteVideo((0, videoApprovalController_1.extractYouTubeId)(oldVideoUrl)).catch((e) => logger_1.default.warn({ e }, "⚠️ Could not delete old YouTube video after replacement — it may need manual cleanup"));
                }
            }
        }
        catch (uploadError) {
            logger_1.default.error(`❌ Replacement video YouTube upload failed: ${uploadError.message}`);
            return res.status(500).json({ error: "Failed to upload the replacement video. Please try again." });
        }
        finally {
            if (localVideoPath && fs_1.default.existsSync(localVideoPath))
                fs_1.default.promises.unlink(localVideoPath).catch(() => { });
            await (0, firebaseStorageService_1.deleteFromStorage)(videoStoragePath).catch(() => { });
        }
        resetFields = {
            status: "pending",
            aiVerdict: aiReview.verdict,
            aiReason: aiReview.reason,
            aiConfidence: aiReview.confidence,
            aiReviewedAt,
            youtubeUploadStatus: newYtStatus.uploadStatus,
            youtubeStatusReason: newYtStatus.statusReason,
            youtubeRegionsBlocked: newYtStatus.regionsBlocked,
            youtubeStatusCheckedAt: newYtStatus.checkedAt,
            // A fresh video replacement supersedes any earlier rejection note.
            rejectionReason: null,
            rejectionAt: null,
        };
        // Same advisory-only notification pattern as a first-time upload —
        // never auto-publishes, just makes sure admin knows a replacement is
        // waiting, same as any fresh submission would.
        try {
            await (0, notificationService_1.notifyAllAdmins)({
                type: "video_replaced",
                emoji: "🔁",
                message: `"${title || existing.title}" had its video replaced and needs review again.`,
                link: "/videos",
            });
        }
        catch (notifyError) {
            logger_1.default.warn(`Failed to create video-replacement admin notification (non-fatal): ${notifyError.message}`);
        }
    }
    try {
        const project = await projectService.update(ownerUserId, id, {
            title,
            description,
            startDate,
            endDate,
            materials,
            categoryName,
            thumbnailPath,
            videoUrl: newVideoUrl,
            desiredPrivacyStatus,
            ...resetFields,
        });
        res.json(project);
    }
    catch (error) {
        if (error instanceof error_1.NotFoundError) {
            return res.status(404).json({ error: error.message });
        }
        logger_1.default.error(`Error ${error}`);
        res.status(500).json({ error: error.message });
    }
};
exports.updateProject = updateProject;
// Shared with adminUpdateProject below — builds the same "🧰 Materials
// used" YouTube description enrichment createProject uses, so an admin
// replacing a video (or editing materials) gets consistent output. Kept as
// a small standalone helper rather than refactoring createProject's inline
// version, to avoid touching already-verified upload-path code.
// One place that builds the YouTube description + tags for an EXISTING project (Nov 2026), so a replaced video
// gets the same readable format as a first upload: description, how it went, materials, category, planning ID,
// hashtags. Returns null if anything fails, and the caller keeps its old behaviour.
async function composeProjectYoutubeDescription(projectId, overrides) {
    try {
        const p = await prismaClient_1.default.project.findUnique({ where: { id: projectId }, include: { category: true } });
        if (!p)
            return null;
        const mats = overrides.materials && overrides.materials.length ? overrides.materials : (p.materials || []);
        const idsOf = (m) => m.id || m.productId;
        const ids = mats.map(idsOf).filter(Boolean);
        let lines = [];
        if (ids.length) {
            const recs = await prismaClient_1.default.material.findMany({ where: { id: { in: ids } }, select: { id: true, name: true } });
            const nameMap = new Map(recs.map((r) => [r.id, r.name]));
            lines = mats
                .map((m) => {
                const name = nameMap.get(idsOf(m) || "") || m.name;
                return name ? `• ${name}${Number(m.quantity) > 1 ? ` x${m.quantity}` : ""}` : null;
            })
                .filter(Boolean);
        }
        const category = overrides.categoryName || p.category?.name || "";
        const planId = typeof p.planId === "string" && /^MG-[A-Z]{1,6}-[A-Z]{1,3}-\d{4,}$/.test(p.planId) ? p.planId : undefined;
        return {
            description: (0, youtubeDescriptionService_1.buildYoutubeDescription)({
                description: overrides.description !== undefined ? overrides.description : (p.description || ""),
                materialLines: lines,
                category,
                planId,
                how: (0, youtubeDescriptionService_1.cleanHowItWent)(p.feeling, p.hoursTaken, p.wentWrong),
            }),
            tags: (0, youtubeDescriptionService_1.youtubeTagsFor)(category),
        };
    }
    catch (e) {
        logger_1.default.warn({ e }, "⚠️ Could not compose the new-format description — using the old one");
        return null;
    }
}
async function buildMaterialsEnrichedDescription(baseDescription, materials) {
    let result = baseDescription || "";
    if (!materials || materials.length === 0)
        return result;
    try {
        const idsOf = (m) => m.id || m.productId;
        const materialIds = materials.map(idsOf).filter(Boolean);
        const materialRecords = await prismaClient_1.default.material.findMany({
            where: { id: { in: materialIds } },
            select: { id: true, name: true },
        });
        const nameMap = new Map(materialRecords.map((m) => [m.id, m.name]));
        const lines = materials
            .map((m) => {
            const name = nameMap.get(idsOf(m) || "");
            if (!name)
                return null;
            return `• ${name}${m.quantity > 1 ? ` x${m.quantity}` : ""}`;
        })
            .filter(Boolean);
        if (lines.length > 0)
            result += `\n\n🧰 Materials used:\n${lines.join("\n")}`;
    }
    catch (matError) {
        logger_1.default.warn({ matError }, "⚠️ Could not enrich description with materials — continuing without it");
    }
    return result;
}
// PUT /admin/project/:id — admin-only, full-power project edit. Unlike the
// child-facing updateProject above, this can also change collaborators and
// replace the actual video file. Deliberately kept as a SEPARATE endpoint
// (not a widened updateProject) so those two extra powers stay admin-only
// until/unless a future session decides children should have them too.
const adminUpdateProject = async (req, res) => {
    const { id } = req.params;
    const { title, description, startDate, endDate, materials, categoryName, thumbnailStoragePath, collaboratorIds, // string[] — each a MiniGuru login email or raw user id
    videoStoragePath, // Firebase Storage path from the SAME signed-upload
    // flow createProject uses (POST /project/request-upload-url)
     } = req.body;
    try {
        const project = await prismaClient_1.default.project.findUnique({
            where: { id },
            select: { id: true, userId: true, status: true, video: true, title: true, description: true },
        });
        if (!project)
            return res.status(404).json({ error: "Project not found" });
        const thumbnailPath = thumbnailStoragePath ? (0, firebaseStorageService_1.publicUrlFor)(thumbnailStoragePath) : undefined;
        // Resolve collaborators, if the admin changed that list. Excludes the
        // owner (same rule createProject/findCollaborator already enforce) and
        // silently skips any id/email that doesn't resolve to a real account,
        // same "fail open, never block the save" spirit as createProject's own
        // challenge validation.
        let resolvedCollaborators = undefined;
        if (Array.isArray(collaboratorIds)) {
            // BUGFIX: MongoDB validates ObjectId format for every OR branch
            // eagerly — passing an email string like "x@miniguru.in" into an
            // {id: c} filter throws "Malformed ObjectID" and kills the WHOLE
            // query, even though the {email: c} branch would have matched fine.
            // Only ever query by id for values that actually look like one.
            const isObjectId = (s) => /^[0-9a-fA-F]{24}$/.test(s);
            const found = await prismaClient_1.default.user.findMany({
                where: {
                    OR: [
                        ...collaboratorIds.filter(isObjectId).map((c) => ({ id: c })),
                        ...collaboratorIds.map((c) => ({ email: c })),
                    ],
                },
                select: { id: true, name: true },
            });
            resolvedCollaborators = found
                .filter((u) => u.id !== project.userId)
                .map((u) => ({ userId: u.id, name: u.name }));
        }
        // Video replacement — only runs if the admin actually uploaded a new
        // file. Uploads the new video to YouTube, deletes the old YouTube
        // video (deleteVideo is the same helper rejectProject already uses —
        // proven in production), then cleans up the temp Firebase Storage
        // copy.
        //
        // BEHAVIOUR CHANGED (Sept 2026): this used to skip AI review entirely
        // and preserve whatever status the project already had, on the theory
        // that an admin replacing a video is "already reviewed." That's the
        // same shape of gap the Sept 17 fix closed for first-time uploads — a
        // NEW video file is new content, whoever uploads it, and must go
        // through the same AI-review-then-admin-approval gate as anything
        // else. An admin replacing a video now resets it to 'pending' with a
        // fresh AI review too, exactly like the child-facing updateProject
        // path — the admin can still approve it again in one click right
        // after if they're confident, but there's no code path left, admin or
        // otherwise, where a new video file goes live without ever being
        // reviewed.
        let newVideoUrl = undefined;
        let resetFields = {};
        if (videoStoragePath && uploadToYouTube) {
            let tempPath = null;
            try {
                tempPath = await (0, firebaseStorageService_1.downloadToTempFile)(videoStoragePath);
                let aiReview;
                try {
                    aiReview = await (0, aiVideoReviewService_1.reviewVideoFile)(tempPath, "video/mp4");
                }
                catch (aiError) {
                    logger_1.default.error(`AI review threw unexpectedly on admin video replacement: ${aiError.message}`);
                    aiReview = { verdict: "UNSURE", reason: "AI review failed unexpectedly — needs human review.", confidence: 0 };
                }
                const aiReviewedAt = new Date();
                resetFields = {
                    status: "pending",
                    aiVerdict: aiReview.verdict,
                    aiReason: aiReview.reason,
                    aiConfidence: aiReview.confidence,
                    aiReviewedAt,
                    // Old video's YouTube status no longer applies — reset to null
                    // now, overwritten below with a fresh snapshot if the upload +
                    // check succeed.
                    youtubeUploadStatus: null,
                    youtubeStatusReason: null,
                    youtubeRegionsBlocked: null,
                    youtubeStatusCheckedAt: null,
                    // A fresh admin-driven video replacement also supersedes any
                    // earlier rejection note.
                    rejectionReason: null,
                    rejectionAt: null,
                };
                const composed = await composeProjectYoutubeDescription(id, {
                    description: description !== undefined ? description : undefined,
                    materials: materials || undefined,
                    categoryName: typeof categoryName === "string" && categoryName ? categoryName : undefined,
                });
                const enrichedDescription = composed?.description ?? await buildMaterialsEnrichedDescription(description !== undefined ? description : (project.description || ""), materials || []);
                const result = await uploadToYouTube(tempPath, {
                    title: title !== undefined ? title : project.title,
                    description: enrichedDescription,
                    tags: composed?.tags ?? ["MiniGuru", "STEM", "Education", "India"],
                });
                newVideoUrl = result?.url;
                // Deliberately NOT calling setVideoPublic here anymore — the
                // project is 'pending' again now, same as any project awaiting
                // approval; publishAndAwardProject (admin's own Approve click)
                // is the only place that ever makes a video public.
                if (checkVideoStatus && result?.videoId) {
                    try {
                        const freshStatus = await checkVideoStatus(result.videoId);
                        resetFields.youtubeUploadStatus = freshStatus.uploadStatus ?? null;
                        resetFields.youtubeStatusReason = freshStatus.statusReason ?? null;
                        resetFields.youtubeRegionsBlocked = freshStatus.regionsBlocked ?? null;
                        resetFields.youtubeStatusCheckedAt = freshStatus.checkedAt ?? null;
                    }
                    catch (statusError) {
                        logger_1.default.warn(`Could not fetch YouTube status for admin-replaced video: ${statusError.message}`);
                    }
                }
                const oldVideoUrl = project.video?.url;
                if (oldVideoUrl && deleteVideo) {
                    await deleteVideo((0, videoApprovalController_1.extractYouTubeId)(oldVideoUrl)).catch((e) => logger_1.default.warn({ e }, "⚠️ Could not delete old YouTube video after replacement — it may need manual cleanup"));
                }
            }
            finally {
                if (tempPath && fs_1.default.existsSync(tempPath))
                    fs_1.default.promises.unlink(tempPath).catch(() => { });
                await (0, firebaseStorageService_1.deleteFromStorage)(videoStoragePath).catch(() => { });
            }
        }
        const updated = await projectService.update(project.userId, id, {
            title,
            description,
            startDate,
            endDate,
            materials,
            categoryName,
            thumbnailPath,
            videoUrl: newVideoUrl,
            collaborators: resolvedCollaborators,
            ...resetFields,
        });
        res.json(updated);
    }
    catch (error) {
        if (error instanceof error_1.NotFoundError) {
            return res.status(404).json({ error: error.message });
        }
        logger_1.default.error({ error }, "❌ Admin update project error");
        res.status(500).json({ error: error.message });
    }
};
exports.adminUpdateProject = adminUpdateProject;
const getProjectById = async (req, res) => {
    const userId = req.user?.userId;
    if (!userId)
        return res.status(401).json({ error: "Unauthorized" });
    const { id } = req.params;
    try {
        const project = await projectService.getById(userId, id);
        // Goins summary for the project page (best-effort: if anything here fails
        // the project is still returned exactly as before).
        let goinsSpent = null;
        let goinsEarned = 0;
        let goinsFromRatings = 0;
        try {
            if (typeof project.goinsSpent === 'number') {
                goinsSpent = project.goinsSpent;
            }
            else {
                const mats = Array.isArray(project.materials) ? project.materials : [];
                const ids = mats.map((m) => m.productId).filter(Boolean);
                if (ids.length > 0) {
                    const recs = await prismaClient_1.default.material.findMany({
                        where: { id: { in: ids } },
                        select: { id: true, goinsPrice: true },
                    });
                    const price = new Map(recs.map((r) => [String(r.id), Number(r.goinsPrice) || 0]));
                    goinsSpent = mats.reduce((s, m) => s + (m.customGoins ?? price.get(String(m.productId)) ?? 0) * (Number(m.quantity) || 0), 0);
                }
                else {
                    goinsSpent = 0;
                }
            }
            const groups = await prismaClient_1.default.goinsEvent.groupBy({
                by: ['source'],
                where: { projectId: id },
                _sum: { amount: true },
            });
            for (const g of groups) {
                if (g.source === 'PROJECT_APPROVAL')
                    goinsEarned += g._sum?.amount || 0;
                if (g.source === 'PEER_RATING')
                    goinsFromRatings += g._sum?.amount || 0;
            }
        }
        catch (e) {
            console.warn('[getProjectById] goins summary skipped:', e.message);
        }
        res.json({ ...project, goinsSpent, goinsEarned, goinsFromRatings });
    }
    catch (error) {
        if (error instanceof error_1.NotFoundError) {
            return res.status(404).json({ error: error.message });
        }
        res.status(500).json({ error: error.message });
    }
};
exports.getProjectById = getProjectById;
const getAllProjectsForUser = async (req, res) => {
    const userId = req.user?.userId;
    if (!userId)
        return res.status(401).json({ error: "Unauthorized" });
    // Same reasoning as createProject: during a child PIN session, "my
    // projects" must mean the CHILD's projects (their linked User.id), not
    // the mentor's own. Falls back to the mentor/normal user otherwise.
    const effectiveUserId = req.subject?.isChild && req.subject.linkedUserId ? req.subject.linkedUserId : userId;
    try {
        const projects = await projectService.getAllForUser(effectiveUserId);
        res.json(projects);
    }
    catch (error) {
        res.status(500).json({ error: error.message });
    }
};
exports.getAllProjectsForUser = getAllProjectsForUser;
const getAllProjects = async (req, res) => {
    const page = parseInt(req.query.page) || 1;
    const limit = parseInt(req.query.limit) || 10;
    if (page < 1 || limit < 1) {
        return res.status(400).json({ error: "Page and limit must be greater than 0" });
    }
    try {
        const { projects, totalProjects } = await projectService.getAll(page, limit);
        res.json({
            projects,
            pagination: {
                totalProjects,
                currentPage: page,
                totalPages: Math.ceil(totalProjects / limit),
                pageSize: limit,
            },
        });
    }
    catch (error) {
        res.status(500).json({ error: error.message });
    }
};
exports.getAllProjects = getAllProjects;
// GET /project/feed — public, no auth required
//
// Replaces the old approach of the Flutter app calling YouTube's own API
// directly from the client (YouTubeService.getChannelVideos in
// youtube_service.dart) to build the home screen's video list. That
// approach had two real problems:
//   1. It hit YouTube Data API v3 quota on EVERY home-screen load, by every
//      user, with zero caching — burning the same shared 10,000 units/day
//      pool that video uploads use, and silently falling back to a fake
//      "placeholder" video list on any failure (network blip, quota hit,
//      timeout) — this is what caused videos to intermittently not load or
//      show placeholders "at times".
//   2. It depended on YouTube's own playlist-indexing catching up after a
//      video went Public, adding avoidable delay right after approval.
//
// This endpoint reads directly from MiniGuru's own database instead —
// zero YouTube API calls, zero quota cost, always consistent the moment a
// video is approved. Field names match exactly what home.dart already
// expects from YouTubeService.getChannelVideos() (videoId, id, title,
// description, channelTitle, viewCount, thumbnail) so the Flutter-side
// change is just swapping which method is called, not the data shape.
const getPublishedVideoFeed = async (req, res) => {
    try {
        const limit = Math.min(50, parseInt(req.query.limit) || 50);
        const projects = await prismaClient_1.default.project.findMany({
            where: { status: "published" },
            orderBy: { updatedAt: "desc" },
            take: limit,
            include: {
                user: { select: { name: true } },
                category: { select: { name: true } },
            },
        });
        const videos = projects
            .filter((p) => p.video?.url) // defensive — skip any malformed record rather than 500
            .map((p) => {
            const videoId = (0, videoApprovalController_1.extractYouTubeId)(p.video.url);
            // Shared/group projects — show every team member's name, not just
            // the owner. channelTitle is a single shared field read identically
            // by every screen (home cards, video detail "by X", rating widget
            // messages), so fixing it here fixes the display everywhere at once.
            const collaboratorNames = p.collaborators || [];
            const teamNames = [p.user?.name || "MiniGuru Maker", ...collaboratorNames.map((c) => c.name)];
            return {
                id: p.id,
                projectId: p.id,
                ownerId: p.userId,
                videoId,
                title: p.title,
                description: p.description,
                // Real category (ProjectCategory.name), the same source of truth
                // used at upload time — was previously never sent to the client,
                // so home.dart's category filter was silently guessing via a
                // text search of title/description against 4 hardcoded words
                // that don't match the real, admin-managed category list.
                category: p.category?.name || null,
                channelTitle: teamNames.join(", "),
                viewCount: 0, // view tracking lives in /api/videos/:id/views — not duplicated here
                // Prefer our own stored thumbnail (set at upload time); fall back
                // to YouTube's own free, no-API-call thumbnail CDN URL — never
                // an empty/broken image.
                thumbnail: p.thumbnail || `https://img.youtube.com/vi/${videoId}/hqdefault.jpg`,
            };
        });
        return res.status(200).json({ videos });
    }
    catch (error) {
        logger_1.default.error(`getPublishedVideoFeed error: ${error.message}`);
        return res.status(500).json({ error: "Failed to load video feed." });
    }
};
exports.getPublishedVideoFeed = getPublishedVideoFeed;
const deleteProjectByID = async (req, res) => {
    const userId = req.user?.userId;
    if (!userId && req.user?.role !== "ADMIN")
        return res.status(401).json({ error: "Unauthorized" });
    // BUGFIX: the route registers this param as :id (adminRoutes.ts), but
    // this was reading req.params.projectId — always undefined, so every
    // delete attempt passed `undefined` to Prisma and 500'd.
    const { id } = req.params;
    try {
        // One ID, one piece of content: remove the shared idea that carries the same planning-sheet ID.
        const gone = await prismaClient_1.default.project.findUnique({ where: { id }, select: { planId: true, userId: true, planSketchPath: true } }).catch(() => null);
        await projectService.deleteById(id);
        if (gone?.planId) {
            const ideaRows = await prismaClient_1.default.idea.findMany({ where: { code: gone.planId, makerUserId: gone.userId }, select: { id: true } }).catch(() => []);
            for (const row of ideaRows) {
                await prismaClient_1.default.ideaTry.deleteMany({ where: { ideaId: row.id } }).catch(() => { });
                await prismaClient_1.default.idea.delete({ where: { id: row.id } }).catch(() => { });
            }
        }
        await (0, sketchStore_1.dropSketchIfUnused)(gone?.planSketchPath);
        res.status(204).end();
    }
    catch (error) {
        if (error instanceof error_1.NotFoundError) {
            return res.status(404).json({ error: error.message });
        }
        res.status(500).json({ error: error.message });
    }
};
exports.deleteProjectByID = deleteProjectByID;
// GET /project/find-collaborator/:miniguruId
// Looks up another user by their MiniGuru ID (login email) so a child can
// add them as a project collaborator while planning. Returns only id+name —
// never anything sensitive. Excludes the requester themselves.
const findCollaborator = async (req, res) => {
    const requesterId = req.user?.userId;
    if (!requesterId)
        return res.status(401).json({ error: "Unauthorized" });
    const { miniguruId } = req.params;
    if (!miniguruId)
        return res.status(400).json({ error: "MiniGuru ID is required" });
    try {
        const user = await prismaClient_1.default.user.findUnique({
            where: { email: miniguruId.trim().toLowerCase() },
            select: { id: true, name: true },
        });
        if (!user) {
            return res.status(404).json({ error: "No MiniGuru account found with that ID" });
        }
        if (user.id === requesterId) {
            return res.status(400).json({ error: "You can't add yourself as a collaborator" });
        }
        return res.status(200).json({ id: user.id, name: user.name });
    }
    catch (error) {
        return res.status(500).json({ error: error.message });
    }
};
exports.findCollaborator = findCollaborator;
/**
 * GET /project/search-collaborators?q=ab
 * Type-ahead for "Working with a friend?" while planning a project.
 *  - Children from the same school / T-LAB (same school account) are listed
 *    first and appear from the very first letter.
 *  - Children from other schools appear only after 3 letters, so the list
 *    cannot be browsed letter by letter.
 *  - Only name, login ID and a same-school flag are returned. Never contact
 *    details, school, city or age. Mentors, parents and admins are not listed.
 */
const searchCollaborators = async (req, res) => {
    const requesterId = req.user?.userId;
    if (!requesterId)
        return res.status(401).json({ error: "Unauthorized" });
    const q = String(req.query.q ?? "").trim().toLowerCase();
    if (q.length < 1 || q.length > 40)
        return res.json({ results: [] });
    try {
        const me = await prismaClient_1.default.user.findUnique({
            where: { id: requesterId },
            select: { id: true, isMentor: true },
        });
        // The school/T-LAB (mentor) accounts whose students count as "same school".
        const myLinks = await prismaClient_1.default.childProfile.findMany({
            where: { linkedUserId: requesterId },
            select: { guardianId: true },
        });
        const guardianIds = Array.from(new Set([
            ...(me?.isMentor ? [requesterId] : []),
            ...myLinks.map((l) => l.guardianId),
        ]));
        const classmates = guardianIds.length
            ? await prismaClient_1.default.childProfile.findMany({
                where: { guardianId: { in: guardianIds }, linkedUserId: { not: null } },
                select: { linkedUserId: true },
                take: 2000,
            })
            : [];
        const sameIds = new Set(classmates.map((c) => c.linkedUserId).filter((id) => !!id && id !== requesterId));
        const nameOrId = {
            OR: [
                { name: { contains: q, mode: "insensitive" } },
                { email: { startsWith: q, mode: "insensitive" } },
            ],
        };
        const MAX = 8;
        const same = sameIds.size
            ? await prismaClient_1.default.user.findMany({
                where: { id: { in: Array.from(sameIds) }, isMentor: false, ...nameOrId },
                select: { id: true, name: true, email: true },
                orderBy: { name: "asc" },
                take: MAX,
            })
            : [];
        let others = [];
        if (q.length >= 3 && same.length < MAX) {
            others = await prismaClient_1.default.user.findMany({
                where: {
                    id: { notIn: [requesterId, ...Array.from(sameIds)] },
                    isMentor: false,
                    role: "USER",
                    ...nameOrId,
                },
                select: { id: true, name: true, email: true },
                orderBy: { name: "asc" },
                take: MAX - same.length,
            });
        }
        return res.json({
            results: [
                ...same.map((u) => ({ id: u.id, name: u.name, loginId: u.email, sameSchool: true })),
                ...others.map((u) => ({ id: u.id, name: u.name, loginId: u.email, sameSchool: false })),
            ],
        });
    }
    catch (error) {
        return res.status(500).json({ error: error.message });
    }
};
exports.searchCollaborators = searchCollaborators;
// Public: how many published projects, and what share was inspired by another child's idea or project.
const getInspirationStats = async (_req, res) => {
    try {
        return res.json(await (0, inspirationService_1.inspirationStats)());
    }
    catch (e) {
        logger_1.default.warn({ e: e?.message }, "inspiration stats failed");
        return res.json({ total: 0, inspired: 0, percent: 0 });
    }
};
exports.getInspirationStats = getInspirationStats;
