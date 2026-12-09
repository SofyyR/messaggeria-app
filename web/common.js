// Funzioni condivise da app ospite e schermate staff
const CFG = window.EROS_CONFIG;
const sb = window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, {
  auth: { persistSession: true, autoRefreshToken: true }
});
const $ = id => document.getElementById(id);
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const pad = n => String(n).padStart(2, "0");
let skew = 0;                                   // differenza tra orologio del server e del telefono
const nowMs = () => Date.now() + skew;
const syncNow = iso => { if (iso) skew = new Date(iso).getTime() - Date.now(); };
const left = iso => Math.max(0, new Date(iso).getTime() - nowMs());
const mmss = ms => { const s = Math.ceil(ms / 1000); return Math.floor(s / 60) + ":" + pad(s % 60); };
const hhmm = iso => new Date(iso).toLocaleTimeString("it-IT", { hour: "2-digit", minute: "2-digit", timeZone: "Europe/Rome" });
const euro = c => (c / 100).toLocaleString("it-IT", { style: "currency", currency: "EUR" });
const photoUrl = p => `${CFG.SUPABASE_URL}/storage/v1/object/public/foto/${p.split("/").map(encodeURIComponent).join("/")}`;
const COLORS = ["#b23a5e", "#7a3fa0", "#c0662d", "#2f7d6d", "#3d5fa8", "#a8323a", "#8a6b1f", "#55703a"];
const color = n => COLORS[(String(n || "?").charCodeAt(0) || 0) % COLORS.length];
const initial = n => esc((String(n || "?").trim()[0] || "?").toUpperCase());

function toast(msg, err, ms) {
  const box = $("toasts"); if (!box) return;
  const d = document.createElement("div"); d.className = "toast" + (err ? " err" : ""); d.textContent = msg;
  box.append(d); while (box.children.length > 2) box.firstChild.remove();
  setTimeout(() => d.remove(), ms || (err ? 5000 : 3500));
}
function cleanErr(m) {
  m = String(m || "Qualcosa è andato storto");
  if (/JWT|not authenticated|Devi accedere/i.test(m)) return "Sessione scaduta: accedi di nuovo";
  if (/Failed to fetch|NetworkError/i.test(m)) return "Connessione assente: riprova tra poco";
  return m.replace(/^.*?ERROR:\s*/, "");
}
async function rpc(name, args) {
  const { data, error } = await sb.rpc(name, args || {});
  if (error) throw new Error(cleanErr(error.message));
  return data;
}
async function act(fn, okMsg) {           // esegue un'azione mostrando errori in modo chiaro
  try { const r = await fn(); if (okMsg) toast(okMsg); return r; }
  catch (e) { toast(cleanErr(e.message), true); return null; }
}
async function payCall(body) {             // pagamenti SumUp gestiti dal database
  if (body.action === "create")
    return rpc("pay_create", { p_purpose: body.purpose, p_qty: body.qty ?? 1, p_offer: body.offer_id ?? null, p_return_url: body.return_url });
  if (body.action === "verify") return rpc("pay_verify", { p_id: body.payment_id });
  throw new Error("Azione non valida");
}
function qrSvg(text) {
  const q = qrcode(0, "M"); q.addData(text); q.make();
  return q.createSvgTag({ cellSize: 4, margin: 0, scalable: true });
}
function feedHtml(f) {
  const a = `<b>${esc(f.a)}</b>`, b = `<b>${esc(f.b)}</b>`;
  if (f.kind === "drink") return `${a} ha inviato un drink a ${b}`;
  if (f.kind === "bottle") return `Il tavolo di ${a} ha invitato ${b} a condividere una bottiglia!`;
  return `${a} ha mandato una foto sul maxischermo`;
}
// ridimensiona una foto prima di caricarla (max 1280px, jpeg)
function shrinkImage(file) {
  return new Promise((res, rej) => {
    const img = new Image(); const url = URL.createObjectURL(file);
    img.onload = () => {
      const k = Math.min(1, 1280 / Math.max(img.width, img.height));
      const c = document.createElement("canvas"); c.width = Math.round(img.width * k); c.height = Math.round(img.height * k);
      c.getContext("2d").drawImage(img, 0, 0, c.width, c.height); URL.revokeObjectURL(url);
      c.toBlob(b => b ? res(b) : rej(new Error("Foto non valida")), "image/jpeg", 0.82);
    };
    img.onerror = () => rej(new Error("Foto non valida")); img.src = url;
  });
}
