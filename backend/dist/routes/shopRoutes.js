"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
const express_1 = require("express");
const crypto_1 = __importDefault(require("crypto"));
const emailService_1 = require("../services/email/emailService");
const prismaClient_1 = __importDefault(require("../utils/prismaClient"));
const authMiddleware_1 = require("../middleware/authMiddleware");
const resolveSubject_1 = require("../middleware/resolveSubject");
const router = (0, express_1.Router)();
const AMAZON_TAG = 'miniguru04-21';
const FROM_EMAIL = process.env.FROM_EMAIL || 'connect@miniguru.in';
// Records one emailed materials list for the admin "tentative earnings"
// estimate. Never blocks or fails the email: any problem is only logged.
async function recordListShare(source, senderName, rows) {
    try {
        const itemCount = rows.length;
        const amazonRows = rows.filter((r) => r.asin);
        const amazonValue = Math.round(amazonRows.reduce((s, r) => s + r.price * r.qty, 0));
        const totalValue = Math.round(rows.reduce((s, r) => s + r.price * r.qty, 0));
        await prismaClient_1.default.listShare.create({
            data: {
                source,
                senderName: senderName ? senderName.slice(0, 80) : null,
                itemCount,
                amazonItems: amazonRows.length,
                amazonValue,
                totalValue,
            },
        });
    }
    catch (e) {
        console.error('recordListShare failed (email was still sent):', e?.message || e);
    }
}
// Optional extra recipients (other parent, school approver). The first address is
// always the main "To"; these go in CC. Max 3, valid format only, no repeats.
// Hidden copy of every order list to the MiniGuru admin inbox (ADMIN_EMAIL) so possible sales can be tracked.
// Nobody sees this address in the email. Skipped when the admin is already the main recipient or a visible CC.
function adminBcc(to, cc = []) {
    const a = String(process.env.ADMIN_EMAIL || '').trim();
    if (!a)
        return [];
    const k = a.toLowerCase();
    if (k === String(to || '').trim().toLowerCase() || cc.some((c) => c.toLowerCase() === k))
        return [];
    return [a];
}
function parseCc(raw, main) {
    const list = Array.isArray(raw)
        ? raw.map((x) => String(x))
        : typeof raw === 'string'
            ? raw.split(/[\s,;]+/)
            : [];
    const seen = new Set([String(main || '').trim().toLowerCase()]);
    const out = [];
    for (const e of list) {
        const v = e.trim();
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(v) || v.length > 120)
            continue;
        const k = v.toLowerCase();
        if (seen.has(k))
            continue;
        seen.add(k);
        out.push(v);
        if (out.length >= 3)
            break;
    }
    return out;
}
// Item name as a tagged single-item Amazon link (keeps the affiliate tag even when the
// buyer opens one item, or pays on another device than the one that opened the cart).
function itemLink(name, asin, url) {
    const n = escHtml(name);
    const a = String(asin || '').trim().toUpperCase();
    if (!/^[A-Z0-9]{10}$/.test(a)) {
        // No usable ASIN: an item the shop swapped to a tagged Amazon SEARCH link still gets a link.
        const u = String(url || '');
        if (u.indexOf('https://www.amazon.in/s?k=') === 0 && u.indexOf('tag=' + AMAZON_TAG) > 0 && u.length < 400) {
            return '<a href="' + escHtml(u) + '" style="color:inherit;text-decoration:underline">' + n + ' (search on Amazon)</a>';
        }
        return n;
    }
    return '<a href="https://www.amazon.in/dp/' + a + '?tag=' + AMAZON_TAG + '" style="color:inherit;text-decoration:underline">' + n + '</a>';
}
// "Buy" button beside each item: the single tagged item link (amazon.in/dp/ASIN?tag=...),
// the style that has always earned the affiliate commission. An item the shop swapped to a
// tagged Amazon search gets "Search"; an item with no Amazon link stays "Local".
function buyCell(asin, url, school) {
    const btn = school
        ? 'display:inline-block;background:#f0f0f0;color:#222;text-decoration:none;padding:4px 10px;border-radius:5px;border:1px solid #ccc;font-size:12px;white-space:nowrap'
        : 'display:inline-block;background:#FF9900;color:#fff;text-decoration:none;padding:5px 12px;border-radius:14px;font-weight:700;font-size:12px;white-space:nowrap';
    const a = String(asin || '').trim().toUpperCase();
    if (/^[A-Z0-9]{10}$/.test(a)) {
        return '<a href="https://www.amazon.in/dp/' + a + '?tag=' + AMAZON_TAG + '" style="' + btn + '">Buy on Amazon &#8599;</a>';
    }
    const u = String(url || '');
    if (u.indexOf('https://www.amazon.in/s?k=') === 0 && u.indexOf('tag=' + AMAZON_TAG) > 0 && u.length < 400) {
        return '<a href="' + escHtml(u) + '" style="' + btn + '">Search &#8599;</a>';
    }
    return school
        ? '<span style="color:#666">Local</span>'
        : '<span style="background:#aaa;color:#fff;padding:2px 8px;border-radius:4px;font-size:12px">Local</span>';
}
// Signature on a kit link (Nov 2026). Only links MiniGuru itself emailed can use the "Forward to purchase"
// button, so the forward endpoint cannot be used to send mail to strangers.
function kitSig(raw) {
    const secret = process.env.JWT_SECRET || process.env.ACCESS_TOKEN_SECRET || 'miniguru-kit';
    return crypto_1.default.createHmac('sha256', secret).update('kit:' + raw).digest('hex').slice(0, 20);
}
// Amazon "add to cart" links, built EXACTLY like the Shop > My Kit button in the app (shop.dart _buildCartUrls):
// ASIN.n and Quantity.n (quantity 1 to 10), then AssociateTag last, 10 items per link.
function exactCartUrls(lines) {
    const merged = new Map();
    for (const l of lines) {
        const a = String(l.asin || '').trim().toUpperCase();
        if (!/^[A-Z0-9]{10}$/.test(a))
            continue;
        merged.set(a, Math.min(999, (merged.get(a) || 0) + Math.max(1, Math.floor(Number(l.qty)) || 1)));
    }
    const items = Array.from(merged.entries());
    const urls = [];
    for (let s = 0; s < items.length; s += 10) {
        const params = items.slice(s, s + 10).map(([a, q], i) => 'ASIN.' + (i + 1) + '=' + a + '&Quantity.' + (i + 1) + '=' + Math.max(1, Math.min(10, q)));
        urls.push('https://www.amazon.in/gp/aws/cart/add.html?' + params.join('&') + '&AssociateTag=' + AMAZON_TAG);
    }
    return urls;
}
function cartButtons(lines, school) {
    const urls = exactCartUrls(lines);
    if (urls.length === 0)
        return '';
    const style = school
        ? 'display:inline-block;margin:4px;background:#FF9900;color:#fff;text-decoration:none;padding:11px 24px;border-radius:6px;font-weight:700;font-size:15px'
        : 'display:inline-block;margin:4px;background:#FF9900;color:#fff;text-decoration:none;padding:13px 28px;border-radius:50px;font-weight:700;font-size:15px';
    const btns = urls.map((u, i) => '<a href="' + escHtml(u) + '" style="' + style + '">&#128722; Add all to Amazon cart' + (urls.length > 1 ? ' (part ' + (i + 1) + ' of ' + urls.length + ')' : '') + '</a>').join('');
    const big = lines.some((l) => Number(l.qty) > 10);
    return '<div style="text-align:center;margin:12px 0 6px">' + btns
        + '<p style="margin:6px 0 0;color:#666;font-size:12px">Amazon opens with the items already in your cart.'
        + (urls.length > 1 ? ' They are in ' + urls.length + ' carts, so please open every part.' : '')
        + (big ? ' An item needed in a quantity above 10 is added as 10; change the number in the cart.' : '')
        + '</p></div>';
}
// "Your kit" page: every item turns green once opened, so nothing is missed or opened twice.
// Only ASIN and quantity travel in the link; names and pictures load on the page from the public list.
// Child's name for emails. The app used to send the placeholder "Your child"; treat placeholders as "no name".
function cleanChildName(v) {
    const n = String(v || '').replace(/[<>]/g, '').replace(/\s+/g, ' ').trim().slice(0, 60);
    return /^(your child|a miniguru viewer|child|student|kid)$/i.test(n) ? '' : n;
}
// "10 Dec, 6:54 pm" in Indian time. A different time in every subject keeps each email as its own message, so older ones are not hidden in a thread.
function stampIST() {
    const d = new Date(Date.now() + 330 * 60000);
    const mon = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.getUTCMonth()];
    const h = d.getUTCHours(), m = d.getUTCMinutes();
    return d.getUTCDate() + ' ' + mon + ', ' + (h % 12 || 12) + ':' + (m < 10 ? '0' : '') + m + ' ' + (h < 12 ? 'am' : 'pm');
}
function kitPageUrl(lines, forName) {
    const merged = new Map();
    for (const l of lines) {
        const a = String(l.asin || '').trim().toUpperCase();
        if (!/^[A-Z0-9]{10}$/.test(a))
            continue;
        merged.set(a, Math.min(999, (merged.get(a) || 0) + Math.max(1, Math.floor(Number(l.qty)) || 1)));
    }
    if (merged.size === 0)
        return null;
    const parts = Array.from(merged.entries()).slice(0, 80).map(([a, q]) => a + '-' + q);
    const joined = parts.join('_');
    // Optional label of whom the list is for (the child's first name); the kit page lets the approver change it.
    const fn = String(forName || '').replace(/[<>&"'\s]+/g, ' ').trim().split(' ')[0].slice(0, 30);
    return 'https://miniguru.in/kit/?i=' + joined + '&s=' + kitSig(joined) + (fn ? '&f=' + encodeURIComponent(fn) : '');
}
function kitButton(url, school) {
    if (!url)
        return '';
    const style = school
        ? 'display:inline-block;background:#12B24A;color:#fff;text-decoration:none;padding:10px 22px;border-radius:6px;font-weight:700;font-size:15px'
        : 'display:inline-block;background:#12B24A;color:#fff;text-decoration:none;padding:12px 28px;border-radius:50px;font-weight:700;font-size:15px';
    return '<div style="text-align:center;margin:12px 0 16px"><a href="' + escHtml(url) + '" style="' + style + '">&#9989; Open my kit page</a>'
        + '<p style="margin:6px 0 0;color:#666;font-size:12px">One page with all items. Each turns green after you open it, so nothing is missed.</p></div>';
}
// Caption above the quick cart. When a list needs more than one cart (10 items each), say so.
function cartNote(itemCount, parts) {
    const caption = '<p style="margin:0 0 6px;color:#666;font-size:13px;text-align:center">Quick cart: adds all ' + itemCount + ' Amazon items at once (if Amazon shows an &quot;Add to Cart&quot; page, press it)</p>';
    if (parts < 2)
        return caption;
    return caption + '<p style="margin:0 0 8px;color:#B45309;font-size:13px;font-weight:700;text-align:center">They are in ' + parts + ' carts. Please open every part so no item is missed.</p>';
}
router.post('/send-to-parent', authMiddleware_1.authenticateTokenOptional, async (req, res) => {
    try {
        const { childName: childNameIn, parentEmail, projectTitle, items } = req.body;
        if (!parentEmail || !items || items.length === 0) {
            return res.status(400).json({ error: 'parentEmail and items are required' });
        }
        // The child's name: what the app sent, else the name on the logged-in account (never for teacher / school accounts).
        let childName = cleanChildName(childNameIn);
        if (!childName && req.user?.userId) {
            try {
                const cu = await prismaClient_1.default.user.findUnique({ where: { id: req.user.userId }, select: { name: true, isMentor: true } });
                if (cu && !cu.isMentor)
                    childName = cleanChildName(cu.name);
            }
            catch (_) { /* name is optional */ }
        }
        const ccList = parseCc(req.body.ccEmails, String(parentEmail));
        // School / T-LAB facilitator accounts send an official purchase request instead of a
        // child's "kit to parent". Checked on the server from the login, so it cannot be faked.
        let schoolMode = false;
        let schoolName = '';
        if (req.body.audience === 'school' && req.user?.userId) {
            const su = await prismaClient_1.default.user.findUnique({
                where: { id: req.user.userId },
                select: { name: true, isMentor: true, mentorType: true, guardianInfo: true },
            });
            if (su && su.isMentor && (su.mentorType === 'SCHOOL' || su.mentorType === 'TLAB')) {
                schoolMode = true;
                schoolName = String(su.guardianInfo?.institutionName || su.name || '').trim().slice(0, 80);
            }
        }
        const ccNote = ccList.length
            ? '<p style="color:#888;font-size:12px;margin:0 0 14px">Also shared with: ' + ccList.map(escHtml).join(', ') + '</p>'
            : '';
        const amazonItems = items.filter((i) => i.amazonASIN);
        // Amazon allows 10 lines per cart link, so longer lists are split into parts of 10
        const cartParts = [];
        for (let s = 0; s < amazonItems.length; s += 10) {
            // 'tag' is the parameter every normal Amazon link uses; 'AssociateTag' is the cart form's own name. Sending both costs nothing.
            const params = new URLSearchParams({ AssociateTag: AMAZON_TAG, tag: AMAZON_TAG });
            amazonItems.slice(s, s + 10).forEach((item, i) => {
                params.append(`ASIN.${i + 1}`, item.amazonASIN);
                params.append(`Quantity.${i + 1}`, String(item.qty));
            });
            cartParts.push(`https://www.amazon.in/gp/aws/cart/add.html?${params.toString()}`);
        }
        const amazonCartUrl = cartParts.length > 0 ? cartParts[0] : null;
        const cartButtonsHtml = cartParts.map((u, idx) => '<a href="' + u + '" style="display:inline-block;margin:6px;background:#FF9900;color:#fff;text-decoration:none;padding:14px 32px;border-radius:50px;font-weight:700;font-size:16px">&#128717; Buy on Amazon' + (cartParts.length > 1 ? ' — part ' + (idx + 1) + ' of ' + cartParts.length : '') + '</a>').join('');
        const totalEst = items.reduce((s, i) => s + (i.priceEstimate || 0) * i.qty, 0);
        const rows = items.map((item) => `<tr>
      <td style="padding:8px 12px;border-bottom:1px solid #eee"><strong>${itemLink(item.name, item.amazonASIN, item.amazonUrl)}</strong></td>
      <td style="padding:8px 12px;border-bottom:1px solid #eee;text-align:center">${escHtml(item.qty)} ${escHtml(item.unit || 'piece')}</td>
      <td style="padding:8px 12px;border-bottom:1px solid #eee;text-align:right">${item.priceEstimate ? '\u20b9' + (item.priceEstimate * item.qty) : '-'}</td>
      <td style="padding:8px 12px;border-bottom:1px solid #eee;text-align:center">${buyCell(item.amazonASIN, item.amazonUrl, false)}</td>
    </tr>`).join('');
        const childHtml = `<!DOCTYPE html><html><body style="font-family:Arial,sans-serif;background:#f5f7ff">
<div style="max-width:600px;margin:30px auto;background:#fff;border-radius:16px;overflow:hidden">
<div style="background:linear-gradient(135deg,#5B6EF5,#7C3AED);padding:28px 32px;text-align:center">
<h1 style="margin:0;color:#fff;font-size:28px">&#129504; MiniGuru</h1>
<p style="margin:6px 0 0;color:rgba(255,255,255,0.85)">STEAM Education Platform</p></div>
<div style="padding:32px">
<h2 style="color:#1a1a2e">&#128722; ${escHtml(childName || 'Your child')} needs materials!</h2>
<p style="color:#555">They planned a STEAM project${projectTitle ? ' <strong>"' + escHtml(projectTitle) + '"</strong>' : ''}. Here are the materials. Tap <strong>Buy on Amazon</strong> next to each item. Amazon opens in a <strong>new tab</strong>: press <strong>Add to Cart</strong> there. Do not forget this step.</p>
${ccNote}
<table width="100%" style="border:1px solid #eee;border-radius:8px;margin-bottom:24px">
<tr style="background:#f5f7ff"><th style="padding:10px 12px;text-align:left;color:#5B6EF5">Material</th><th style="color:#5B6EF5">Qty</th><th style="color:#5B6EF5">Est.</th><th style="color:#5B6EF5">Buy</th></tr>
${rows}
${totalEst > 0 ? '<tr style="background:#f5f7ff"><td colspan="2" style="padding:10px 12px;font-weight:700">Total</td><td style="padding:10px 12px;font-weight:700;color:#5B6EF5;text-align:right">&#8377;' + totalEst + '</td><td></td></tr>' : ''}
</table>
${cartButtons(items.map((i) => ({ asin: i.amazonASIN, qty: i.qty })), false)}
${kitButton(kitPageUrl(items.map((i) => ({ asin: i.amazonASIN, qty: i.qty })), childName), false)}
<p style="color:#aaa;font-size:12px;text-align:center;margin:0 0 18px">Prices are estimates. Pay via UPI, card or COD.</p>
<div style="background:#f0f4ff;border-radius:10px;padding:16px 20px">
<p style="margin:0;color:#5B6EF5;font-weight:700">&#9989; What happens next?</p>
<p style="margin:8px 0 0;color:#444">Once they get the materials, they build, film, and upload to MiniGuru. On approval they earn Goins!</p></div></div>
<div style="background:#f5f7ff;padding:20px 32px;text-align:center;border-top:1px solid #eee">
<p style="margin:0;color:#aaa;font-size:12px">MiniGuru Innovation Pvt Ltd &middot; Ujjain, Madhya Pradesh<br>
<a href="https://miniguru.in" style="color:#5B6EF5">miniguru.in</a> &middot; <a href="mailto:connect@miniguru.in" style="color:#5B6EF5">connect@miniguru.in</a></p></div></div>
</body></html>`;
        // Official, low-key purchase request (school / T-LAB accounts): plain wording, logo at the bottom.
        const forOf = (item) => escHtml(String(item.forWho || '').trim().slice(0, 40) || 'STEAM LAB');
        const recipient = String(req.body.recipientName || '').replace(/[<>]/g, '').trim().slice(0, 60);
        const schoolRows = items.map((item) => `<tr>
      <td style="padding:6px 10px;border-bottom:1px solid #e5e5e5">${itemLink(item.name, item.amazonASIN, item.amazonUrl)}</td>
      <td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:center;font-size:13px">${forOf(item)}</td>
      <td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:center">${escHtml(item.qty)} ${escHtml(item.unit || 'piece')}</td>
      <td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:right">${item.priceEstimate ? '&#8377;' + item.priceEstimate * item.qty : '-'}</td>
      <td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:center">${buyCell(item.amazonASIN, item.amazonUrl, true)}</td>
    </tr>`).join('');
        const schoolHtml = `<!DOCTYPE html><html><body style="font-family:Arial,sans-serif;background:#ffffff;color:#222">
<div style="max-width:620px;margin:0 auto;padding:24px;font-size:15px;line-height:1.55">
<p>Dear ${recipient ? escHtml(recipient) : 'Purchase Department'},</p>
<p>The T-LAB facilitator at <strong>${escHtml(schoolName || 'our school')}</strong> requests the purchase of the items below for the STEAM LAB${projectTitle ? ' (' + escHtml(projectTitle) + ')' : ''}. Please review the list and place the order.</p>
${ccList.length ? '<p style="color:#666;font-size:13px;margin:0 0 12px">Marked to ' + ccList.map(escHtml).join(', ') + ' to keep them in the loop and for approval.</p>' : ''}
<p style="margin:0 0 6px">Tap <strong>Buy on Amazon</strong> next to each item. Amazon opens in a <strong>new tab</strong>: press <strong>Add to Cart</strong> there, then return to this list.</p>
<table width="100%" style="border-collapse:collapse;border:1px solid #e5e5e5;margin:14px 0;font-size:14px">
<tr style="background:#f6f6f6"><th style="padding:7px 10px;text-align:left">Item</th><th style="padding:7px 10px">For</th><th style="padding:7px 10px">Qty</th><th style="padding:7px 10px;text-align:right">Est.</th><th style="padding:7px 10px">Buy</th></tr>
${schoolRows}
${totalEst > 0 ? '<tr><td colspan="3" style="padding:8px 10px;font-weight:700">Estimated total</td><td style="padding:8px 10px;font-weight:700;text-align:right">&#8377;' + totalEst + '</td><td></td></tr>' : ''}
</table>
${cartButtons(items.map((i) => ({ asin: i.amazonASIN, qty: i.qty })), true)}
${kitButton(kitPageUrl(items.map((i) => ({ asin: i.amazonASIN, qty: i.qty })), childName), true)}
<p style="color:#888;font-size:12px;margin:8px 0 0">Prices are estimates; please check the current price on Amazon. Items marked Local are best bought nearby.</p>
<p style="margin-top:22px">Regards,<br>T-LAB facilitator, ${escHtml(schoolName || 'our school')}</p>
<hr style="border:none;border-top:1px solid #e5e5e5;margin:26px 0 14px">
<div style="text-align:center;color:#999;font-size:12px">
<img src="https://miniguru.in/icons/Icon-192.png" width="32" height="32" alt="MiniGuru" style="border-radius:8px"><br>
Sent through MiniGuru &middot; MiniGuru Innovation Pvt Ltd, Ujjain, Madhya Pradesh<br>
<a href="https://miniguru.in" style="color:#999">miniguru.in</a> &middot; <a href="mailto:connect@miniguru.in" style="color:#999">connect@miniguru.in</a></div>
</div></body></html>`;
        const html = schoolMode ? schoolHtml : childHtml;
        const forNames = Array.from(new Set(items.map((i) => String(i.forWho || '').trim().slice(0, 30)).filter(Boolean))).slice(0, 3);
        await (0, emailService_1.sendEmail)({
            to: String(parentEmail).trim(),
            ...(ccList.length ? { cc: ccList } : {}),
            ...(adminBcc(String(parentEmail), ccList).length ? { bcc: adminBcc(String(parentEmail), ccList) } : {}),
            subject: (schoolMode
                ? `Purchase request${schoolName ? ' - ' + schoolName : ''}${forNames.length ? ' - for ' + forNames.join(', ') : ''} (${items.length} items) - ${stampIST()}`
                : `${childName ? childName + ' needs materials' : 'Materials list'}: ${String(projectTitle || (items[0] && items[0].name) || 'STEAM project').slice(0, 50)} (${items.length} items) - ${stampIST()}`).slice(0, 150),
            html,
            fromOverride: emailService_1.OFFICIAL_FROM, // now the same connect@ address as all other mail
            kind: schoolMode ? 'purchase-request' : 'kit-to-parent',
            reference: `${schoolMode ? 'Purchase request' : 'Kit'} for ${String(childName || 'a child').slice(0, 40)} - ${items.length} items${projectTitle ? ' - ' + String(projectTitle).slice(0, 60) : ''}`,
        });
        await recordListShare('send-to-parent', String(childName || ''), items.map((i) => ({
            asin: !!i.amazonASIN,
            price: Number(i.priceEstimate) > 0 ? Number(i.priceEstimate) : 0,
            qty: Math.max(1, Math.min(999, Math.floor(Number(i.qty)) || 1)),
        })));
        return res.status(200).json({ success: true, amazonCartUrl, itemCount: items.length });
    }
    catch (err) {
        return res.status(500).json({ error: 'Failed to send email', detail: err.message });
    }
});
// ── POST /shop/send-list ─────────────────────────────────────────────────────
// Emails a materials LIST (a T-LAB / Home Corner kit) to a parent or a school
// purchase department. Separate from /send-to-parent (children's flow, left
// untouched): neutral wording, Amazon cart links in parts of 10 lines, same
// ASIN merged, user text HTML-escaped, and a small per-IP limit because the
// endpoint is public.
const listSendLog = new Map();
function escHtml(s) {
    return String(s === undefined || s === null ? '' : s)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;');
}
router.post('/send-list', async (req, res) => {
    try {
        const ip = String(req.headers['x-forwarded-for'] || req.ip || 'unknown').split(',')[0].trim();
        const now = Date.now();
        const recent = (listSendLog.get(ip) || []).filter((t) => now - t < 60 * 60 * 1000);
        if (recent.length >= 5) {
            return res.status(429).json({ error: 'Too many emails sent from here — please try again in an hour.' });
        }
        const body = req.body || {};
        const email = typeof body.recipientEmail === 'string' ? body.recipientEmail.trim() : '';
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
            return res.status(400).json({ error: 'Please enter a valid email address.' });
        }
        if (!Array.isArray(body.items) || body.items.length === 0 || body.items.length > 150) {
            return res.status(400).json({ error: 'The list needs between 1 and 150 items.' });
        }
        const clean = body.items
            .map((i) => ({
            name: String((i && i.name) || '').slice(0, 120),
            qty: Math.max(1, Math.min(999, Math.floor(Number(i && i.qty)) || 1)),
            unit: String((i && i.unit) || 'piece').slice(0, 40),
            asin: /^[A-Z0-9]{10}$/i.test(String((i && i.amazonASIN) || '')) ? String(i.amazonASIN).toUpperCase() : '',
            price: Number(i && i.priceEstimate) > 0 ? Math.round(Number(i.priceEstimate)) : 0,
        }))
            .filter((i) => i.name);
        if (clean.length === 0) {
            return res.status(400).json({ error: 'The list is empty.' });
        }
        const listTitle = String(body.listTitle || 'Materials list').slice(0, 100);
        const senderName = String(body.senderName || '').trim().slice(0, 80);
        // 'school' = a purchase request to a school office / approver; anything else = a parent.
        const isSchool = body.audience === 'school';
        const ccList = parseCc(body.ccEmails, email);
        const ccNote = ccList.length
            ? '<p style="color:#888;font-size:12px;margin:0 0 14px">Also shared with: ' + ccList.map(escHtml).join(', ') + '</p>'
            : '';
        // Amazon cart links: same ASIN merged, 10 lines per link.
        const merged = new Map();
        clean.forEach((i) => {
            if (i.asin)
                merged.set(i.asin, Math.min(999, (merged.get(i.asin) || 0) + i.qty));
        });
        const asinList = Array.from(merged.entries());
        const cartUrls = [];
        for (let s = 0; s < asinList.length; s += 10) {
            // 'tag' is the parameter every normal Amazon link uses; 'AssociateTag' is the cart form's own name. Sending both costs nothing.
            const params = new URLSearchParams({ AssociateTag: AMAZON_TAG, tag: AMAZON_TAG });
            asinList.slice(s, s + 10).forEach(([asin, qty], idx) => {
                params.append(`ASIN.${idx + 1}`, asin);
                params.append(`Quantity.${idx + 1}`, String(qty));
            });
            cartUrls.push(`https://www.amazon.in/gp/aws/cart/add.html?${params.toString()}`);
        }
        const total = clean.reduce((sum, i) => sum + i.price * i.qty, 0);
        const rows = clean
            .map((i) => `<tr>
      <td style="padding:8px 12px;border-bottom:1px solid #eee"><strong>${itemLink(i.name, i.asin)}</strong></td>
      <td style="padding:8px 12px;border-bottom:1px solid #eee;text-align:center">${i.qty} ${escHtml(i.unit)}</td>
      <td style="padding:8px 12px;border-bottom:1px solid #eee;text-align:right">${i.price ? '&#8377;' + i.price * i.qty : '-'}</td>
      <td style="padding:8px 12px;border-bottom:1px solid #eee;text-align:center">${buyCell(i.asin, '', false)}</td>
    </tr>`)
            .join('');
        const buttons = cartUrls
            .map((u, idx) => `<a href="${u}" style="display:inline-block;margin:6px;background:#FF9900;color:#fff;text-decoration:none;padding:13px 28px;border-radius:50px;font-weight:700;font-size:15px">&#128717; Buy on Amazon${cartUrls.length > 1 ? ' — part ' + (idx + 1) + ' of ' + cartUrls.length : ''}</a>`)
            .join('');
        const html = `<!DOCTYPE html><html><body style="font-family:Arial,sans-serif;background:#f5f7ff">
<div style="max-width:640px;margin:30px auto;background:#fff;border-radius:16px;overflow:hidden">
<div style="background:linear-gradient(135deg,#1B5E20,#2E7D32);padding:26px 32px;text-align:center">
<h1 style="margin:0;color:#fff;font-size:26px">&#129504; MiniGuru</h1>
<p style="margin:6px 0 0;color:rgba(255,255,255,0.85)">${isSchool ? 'Purchase request' : 'Materials list'}</p></div>
<div style="padding:30px">
<h2 style="color:#1a1a2e;margin-top:0">&#128203; ${isSchool ? 'Purchase request: ' : ''}${escHtml(listTitle)}</h2>
<p style="color:#555">${isSchool
            ? (senderName ? escHtml(senderName) : 'A teacher') + ' is requesting your purchase of the items below. Please review the list and place the order.'
            : (senderName ? escHtml(senderName) + ' has' : 'Someone has') + ' shared this materials list with you. Quantities and items were chosen from MiniGuru\'s recommended list.'}</p>
${ccNote}
<p style="color:#555;margin:0 0 10px">Tap <strong>Buy on Amazon</strong> next to each item. Amazon opens in a <strong>new tab</strong>: press <strong>Add to Cart</strong> there, then return to this list.</p>
<table width="100%" style="border:1px solid #eee;border-radius:8px;margin-bottom:22px">
<tr style="background:#f1f8f1"><th style="padding:10px 12px;text-align:left;color:#1B5E20">Material</th><th style="color:#1B5E20">Qty</th><th style="color:#1B5E20">Est.</th><th style="color:#1B5E20">Buy</th></tr>
${rows}
${total > 0 ? '<tr style="background:#f1f8f1"><td colspan="2" style="padding:10px 12px;font-weight:700">Estimated total</td><td style="padding:10px 12px;font-weight:700;color:#1B5E20;text-align:right">&#8377;' + total + '</td><td></td></tr>' : ''}
</table>
${cartButtons(asinList.map(([a, q]) => ({ asin: a, qty: q })), isSchool)}
${kitButton(kitPageUrl(asinList.map(([a, q]) => ({ asin: a, qty: q }))), isSchool)}
<p style="color:#aaa;font-size:12px;text-align:center;margin:0 0 10px">Prices are estimates — please check the current price on Amazon. Items marked Local are best bought nearby.</p>
</div>
<div style="background:#f5f7ff;padding:18px 32px;text-align:center;border-top:1px solid #eee">
<p style="margin:0;color:#aaa;font-size:12px">MiniGuru Innovation Pvt Ltd &middot; Ujjain, Madhya Pradesh<br>
<a href="https://miniguru.in" style="color:#1B5E20">miniguru.in</a> &middot; <a href="mailto:connect@miniguru.in" style="color:#1B5E20">connect@miniguru.in</a></p></div></div>
</body></html>`;
        await (0, emailService_1.sendEmail)({
            to: email,
            ...(ccList.length ? { cc: ccList } : {}),
            ...(adminBcc(email, ccList).length ? { bcc: adminBcc(email, ccList) } : {}),
            subject: (isSchool
                ? `Purchase request${senderName ? ' from ' + senderName : ''}: ${listTitle} (${clean.length} items) - ${stampIST()}`
                : `Materials list${senderName ? ' from ' + senderName : ''}: ${listTitle} (${clean.length} items) - ${stampIST()}`).slice(0, 150),
            html,
            fromOverride: emailService_1.OFFICIAL_FROM,
            kind: 'materials-list',
            reference: `List "${listTitle.slice(0, 60)}"${senderName ? ' by ' + senderName : ''} - ${clean.length} items`,
        });
        listSendLog.set(ip, [...recent, now]);
        await recordListShare('send-list', senderName, clean.map((i) => ({ asin: !!i.asin, price: i.price, qty: i.qty })));
        return res.status(200).json({ success: true, itemCount: clean.length, cartParts: cartUrls.length });
    }
    catch (err) {
        if (String((err && err.message) || '').includes('EMAIL_QUOTA_EXCEEDED')) {
            return res.status(503).json({ error: "We've reached today's email limit — please try again tomorrow." });
        }
        console.error('POST /shop/send-list error:', err);
        return res.status(500).json({ error: 'Could not send the email right now.' });
    }
});
// ── POST /shop/forward-kit ───────────────────────────────────────────────────
// The kit page's "Approve and send to purchase" button (Nov 2026). A teacher / approver ticks items and
// edits quantities on the kit page, then this emails ONLY the ticked items to the purchase department
// (optional office cc, admin gets a hidden BCC copy). Public, but the kit link must carry MiniGuru's own signature,
// and sends are limited per link and per address.
const kitForwardLog = new Map();
router.post('/forward-kit', async (req, res) => {
    try {
        const b = req.body || {};
        const raw = String(b.i || '').slice(0, 2000);
        const sig = String(b.s || '');
        const good = kitSig(raw);
        if (!raw || sig.length !== good.length || !crypto_1.default.timingSafeEqual(Buffer.from(sig), Buffer.from(good))) {
            return res.status(403).json({ error: 'This kit link cannot forward. Please open it again from your email.' });
        }
        const asked = new Map();
        for (const p of raw.split('_')) {
            const [a, q] = p.split('-');
            const asin = String(a || '').toUpperCase();
            if (/^[A-Z0-9]{10}$/.test(asin))
                asked.set(asin, Math.max(1, Math.min(999, parseInt(q, 10) || 1)));
        }
        const ip = String(req.headers['x-forwarded-for'] || req.ip || 'unknown').split(',')[0].trim();
        const now = Date.now();
        const byLink = (kitForwardLog.get('s:' + sig) || []).filter((t) => now - t < 24 * 3600 * 1000);
        const byIp = (kitForwardLog.get('ip:' + ip) || []).filter((t) => now - t < 3600 * 1000);
        if (byLink.length >= 5 || byIp.length >= 10) {
            return res.status(429).json({ error: 'This list was already sent several times. Please try again later.' });
        }
        const to = typeof b.to === 'string' ? b.to.trim() : '';
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(to) || to.length > 120) {
            return res.status(400).json({ error: 'Please enter the purchase department email address.' });
        }
        const cc = parseCc(b.ccEmails, to);
        const approver = String(b.approverName || '').replace(/[<>]/g, '').trim().slice(0, 60);
        const note = String(b.note || '').replace(/[<>]/g, '').trim().slice(0, 300);
        const role = String(b.role || '').replace(/[<>]/g, '').trim().slice(0, 60);
        const org = String(b.org || '').replace(/[<>]/g, '').trim().slice(0, 80);
        const whoLine = [approver, role, org].filter(Boolean).join(', ');
        const forMap = new Map();
        const chosen = new Map();
        for (const it of Array.isArray(b.items) ? b.items.slice(0, 80) : []) {
            const asin = String(it && it.asin || '').toUpperCase();
            if (!asked.has(asin))
                continue; // only items that were on the original list
            chosen.set(asin, Math.max(1, Math.min(999, Math.floor(Number(it.qty)) || 1)));
            forMap.set(asin, String(it.forWho || '').replace(/[<>]/g, '').trim().slice(0, 40) || 'STEAM LAB');
        }
        if (chosen.size === 0)
            return res.status(400).json({ error: 'Please tick at least one item.' });
        const lines = Array.from(chosen.entries()).map(([asin, qty]) => ({ asin, qty }));
        const mats = await prismaClient_1.default.material.findMany({
            where: { amazonASIN: { in: lines.map((l) => l.asin) } },
            select: { amazonASIN: true, name: true, unit: true, priceEstimate: true },
        });
        const info = new Map();
        mats.forEach((m) => { const k = String(m.amazonASIN || '').toUpperCase(); if (k && !info.has(k))
            info.set(k, m); });
        let total = 0;
        const rows = lines.map((l) => {
            const m = info.get(l.asin) || {};
            const price = Number(m.priceEstimate) > 0 ? Number(m.priceEstimate) * l.qty : 0;
            total += price;
            const was = asked.get(l.asin) || l.qty;
            return '<tr>'
                + '<td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:center;color:#12B24A;font-weight:700">&#10004;</td>'
                + '<td style="padding:6px 10px;border-bottom:1px solid #e5e5e5">' + itemLink(m.name || 'Amazon product', l.asin) + '</td>'
                + '<td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:center">' + escHtml(forMap.get(l.asin) || 'STEAM LAB') + '</td>'
                + '<td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:center">' + l.qty + ' ' + escHtml(m.unit || 'piece')
                + (was !== l.qty ? '<div style="color:#999;font-size:11px">asked for ' + was + '</div>' : '') + '</td>'
                + '<td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:right">' + (price ? '&#8377;' + price : '-') + '</td>'
                + '<td style="padding:6px 10px;border-bottom:1px solid #e5e5e5;text-align:center">' + buyCell(l.asin, '', true) + '</td></tr>';
        }).join('');
        const notAsked = asked.size - lines.length;
        const html = '<!DOCTYPE html><html><body style="font-family:Arial,sans-serif;background:#ffffff;color:#222">'
            + '<div style="max-width:620px;margin:0 auto;padding:24px;font-size:15px;line-height:1.55">'
            + '<p>Dear Purchase Department,</p>'
            + '<p><strong>' + (whoLine ? escHtml(whoLine) : 'The approver') + '</strong> has approved the items below for purchase'
            + (notAsked > 0 ? ' (' + notAsked + ' item' + (notAsked > 1 ? 's' : '') + ' on the original list were not approved and are not included)' : '') + '.</p>'
            + (note ? '<p style="background:#f6f6f6;padding:8px 12px;border-radius:6px">Note: ' + escHtml(note) + '</p>' : '')
            + (cc.length ? '<p style="color:#666;font-size:13px;margin:0 0 12px">Marked to ' + cc.map(escHtml).join(', ') + ' to keep them in the loop.</p>' : '')
            + '<table width="100%" style="border-collapse:collapse;border:1px solid #e5e5e5;margin:14px 0;font-size:14px">'
            + '<tr style="background:#f6f6f6"><th style="padding:7px 10px">Approved</th><th style="padding:7px 10px;text-align:left">Item</th><th style="padding:7px 10px">For</th><th style="padding:7px 10px">Qty</th><th style="padding:7px 10px;text-align:right">Est.</th><th style="padding:7px 10px"></th></tr>'
            + rows
            + (total > 0 ? '<tr><td colspan="4" style="padding:8px 10px;font-weight:700">Estimated total</td><td style="padding:8px 10px;font-weight:700;text-align:right">&#8377;' + total + '</td><td></td></tr>' : '')
            + '</table>'
            + cartButtons(lines, true)
            + '<p style="color:#888;font-size:12px;margin:8px 0 0">Prices are estimates; please check the current price on Amazon. Only the items above are approved: nothing else should be bought.</p>'
            + '<hr style="border:none;border-top:1px solid #e5e5e5;margin:26px 0 14px">'
            + '<div style="text-align:center;color:#999;font-size:12px"><img src="https://miniguru.in/icons/Icon-192.png" width="32" height="32" alt="MiniGuru" style="border-radius:8px"><br>'
            + 'Sent through MiniGuru &middot; MiniGuru Innovation Pvt Ltd, Ujjain, Madhya Pradesh<br>'
            + '<a href="https://miniguru.in" style="color:#999">miniguru.in</a> &middot; <a href="mailto:connect@miniguru.in" style="color:#999">connect@miniguru.in</a></div>'
            + '</div></body></html>';
        await (0, emailService_1.sendEmail)({
            to,
            ...(cc.length ? { cc } : {}),
            ...(adminBcc(to, cc).length ? { bcc: adminBcc(to, cc) } : {}),
            subject: ('Approved purchase request' + (approver ? ' from ' + approver : '') + ' - ' + lines.length + ' items').slice(0, 150),
            html,
            fromOverride: emailService_1.OFFICIAL_FROM,
            kind: 'purchase-request',
            reference: 'Approved list - ' + lines.length + ' of ' + asked.size + ' items' + (approver ? ' - ' + approver.slice(0, 40) : ''),
        });
        kitForwardLog.set('s:' + sig, [...byLink, now]);
        kitForwardLog.set('ip:' + ip, [...byIp, now]);
        // Not recorded as a new list: the same list was already counted when it was first emailed, so counting
        // the approved copy again would add the same money twice to the admin Amazon estimate.
        return res.status(200).json({ success: true, itemCount: lines.length });
    }
    catch (err) {
        if (String((err && err.message) || '').includes('EMAIL_QUOTA_EXCEEDED')) {
            return res.status(503).json({ error: "We've reached today's email limit. Please try again tomorrow." });
        }
        console.error('POST /shop/forward-kit error:', err?.message || err);
        return res.status(500).json({ error: 'Could not send the email right now.' });
    }
});
// Stays public/no-auth-required — a child suggesting a material while
// planning may not always be mid-session-valid. But when a valid token
// IS present, authenticateTokenOptional attaches it so the suggestion
// isn't attributed to "Anonymous" for no reason.
router.post('/suggest', authMiddleware_1.authenticateTokenOptional, async (req, res) => {
    try {
        const { childName, suggestion, category, requestedGoinsPrice, projectContext } = req.body;
        if (!suggestion || suggestion.trim().length < 3) {
            return res.status(400).json({ error: 'suggestion required (min 3 chars)' });
        }
        let goinsPrice = null;
        if (requestedGoinsPrice !== undefined && requestedGoinsPrice !== null && requestedGoinsPrice !== '') {
            const parsed = parseInt(String(requestedGoinsPrice), 10);
            if (!Number.isNaN(parsed) && parsed >= 0 && parsed <= 100000)
                goinsPrice = parsed;
        }
        const loggedInUser = req.user;
        // A product found on Amazon is suggested only once per person (visitors: once overall).
        const asinMatch = String(suggestion).match(/\/dp\/([A-Z0-9]{10})/);
        // Visitors who are not logged in never create suggestions from Amazon search
        // (this also covers older app versions that still send them).
        if (asinMatch && !loggedInUser?.id) {
            return res.status(201).json({ success: true, message: 'Thanks for your suggestion!' });
        }
        if (asinMatch) {
            const dup = await prismaClient_1.default.productSuggestion.findFirst({
                where: {
                    suggestion: { contains: asinMatch[1] },
                    ...(loggedInUser?.id ? { userId: loggedInUser.id } : {}),
                },
                select: { id: true },
            });
            if (dup)
                return res.status(201).json({ success: true, message: 'Thanks for your suggestion!' });
        }
        await prismaClient_1.default.productSuggestion.create({
            data: {
                childName: loggedInUser?.name || childName?.trim() || null,
                userId: loggedInUser?.id || null,
                suggestion: suggestion.trim(),
                category: category?.trim() || null,
                requestedGoinsPrice: goinsPrice,
                projectContext: projectContext?.trim() || null,
            },
        });
        return res.status(201).json({ success: true, message: 'Thanks for your suggestion!' });
    }
    catch (err) {
        return res.status(500).json({ error: 'Failed to save suggestion' });
    }
});
// ── Saved items: Amazon products kept for later buying (Oct 2026) ───────────
router.get('/saved', authMiddleware_1.authenticateToken, resolveSubject_1.resolveSubject, async (req, res) => {
    try {
        const userId = req.user?.userId;
        const items = await prismaClient_1.default.savedItem.findMany({
            where: { userId }, orderBy: { createdAt: 'desc' }, take: 50,
        });
        res.json({ items });
    }
    catch (err) {
        res.status(500).json({ error: 'Could not load saved items' });
    }
});
router.post('/saved', authMiddleware_1.authenticateToken, resolveSubject_1.resolveSubject, async (req, res) => {
    try {
        const userId = req.user?.userId;
        const asin = String(req.body?.asin || '').trim().toUpperCase();
        const title = String(req.body?.title || '').trim().slice(0, 200);
        if (!/^[A-Z0-9]{10}$/.test(asin) || !title)
            return res.status(400).json({ error: 'asin and title are required' });
        const db = prismaClient_1.default;
        const existing = await db.savedItem.findFirst({ where: { userId, asin } });
        if (existing)
            return res.json({ item: existing, already: true });
        const count = await db.savedItem.count({ where: { userId } });
        if (count >= 50)
            return res.status(400).json({ error: 'You have 50 saved items. Remove one first.' });
        const price = Number(req.body?.priceRupees);
        const item = await db.savedItem.create({
            data: {
                userId, asin, title,
                imageUrl: req.body?.imageUrl ? String(req.body.imageUrl).slice(0, 500) : null,
                priceRupees: Number.isFinite(price) && price >= 0 ? Math.round(price) : null,
                seller: req.body?.seller ? String(req.body.seller).slice(0, 120) : null,
            },
        });
        res.status(201).json({ item });
    }
    catch (err) {
        res.status(500).json({ error: 'Could not save this item' });
    }
});
router.delete('/saved/:id', authMiddleware_1.authenticateToken, resolveSubject_1.resolveSubject, async (req, res) => {
    try {
        const userId = req.user?.userId;
        const db = prismaClient_1.default;
        const row = await db.savedItem.findFirst({ where: { id: req.params.id, userId } });
        if (!row)
            return res.status(404).json({ error: 'Not found' });
        await db.savedItem.delete({ where: { id: row.id } });
        res.json({ ok: true });
    }
    catch (err) {
        res.status(500).json({ error: 'Could not remove this item' });
    }
});
exports.default = router;
