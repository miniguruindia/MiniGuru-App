"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.normalizeMaterials = normalizeMaterials;
const crypto_1 = require("crypto");
// A material the child typed themselves arrives as custom_<goins>_<name in base64url>.
const CUSTOM = /^custom_(\d{1,3})_([A-Za-z0-9_=-]+)$/;
const MAX_CUSTOM_ITEMS = 5;
const MAX_CUSTOM_QTY = 10;
function normalizeMaterials(raw) {
    const out = [];
    let customCount = 0;
    for (const m of raw) {
        const id = String(m?.productId || m?.id || "");
        const quantity = Math.max(1, Math.min(99, Math.floor(Number(m?.quantity)) || 1));
        const custom = CUSTOM.exec(id);
        if (custom) {
            const name = Buffer.from(custom[2], "base64url").toString("utf8").trim().slice(0, 40);
            if (!name || customCount >= MAX_CUSTOM_ITEMS)
                continue;
            customCount++;
            out.push({
                productId: (0, crypto_1.randomBytes)(12).toString("hex"),
                quantity: Math.min(quantity, MAX_CUSTOM_QTY),
                name,
                customGoins: Math.max(10, Math.min(50, Number(custom[1]))),
            });
        }
        else if (/^[a-f0-9]{24}$/i.test(id)) {
            out.push({ productId: id, quantity });
        }
    }
    return out;
}
