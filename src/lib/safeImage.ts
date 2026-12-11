// Deep image check: real file signature, no embedded script/executable content, and it must decode as an image.
const SIGS: { type: string; test: (b: Uint8Array) => boolean }[] = [
  { type: "image/png", test: (b) => b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47 },
  { type: "image/jpeg", test: (b) => b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff },
  { type: "image/webp", test: (b) => String.fromCharCode(...b.slice(0, 4)) === "RIFF" && String.fromCharCode(...b.slice(8, 12)) === "WEBP" },
  { type: "image/gif", test: (b) => String.fromCharCode(...b.slice(0, 4)) === "GIF8" },
];
const BAD = /<\?php|<script|<html|<iframe|javascript:|eval\(|base64_decode|#!\/bin|<%@|powershell|cmd\.exe/i;

export async function checkImageFile(file: File): Promise<string | null> {
  if (file.size === 0) return "This file is empty.";
  const bytes = new Uint8Array(await file.arrayBuffer());
  const sig = SIGS.find((s) => s.test(bytes));
  if (!sig) return "This file is not a real PNG, JPG, WEBP or GIF image.";
  if (bytes[0] === 0x4d && bytes[1] === 0x5a) return "This file contains program code and was blocked.";
  const text = new TextDecoder("latin1").decode(bytes);
  if (BAD.test(text) || text.includes("MZ\x90\x00")) return "This image contains hidden code and was blocked for safety.";
  try {
    const bmp = await createImageBitmap(new Blob([bytes], { type: sig.type }));
    const ok = bmp.width > 0 && bmp.height > 0;
    bmp.close();
    if (!ok) return "This image could not be read.";
  } catch {
    return "This image is damaged or unsafe and was blocked.";
  }
  return null;
}

const PASSED = new WeakSet<Event>();

/** Inspects every image chosen in any file picker before the page sees it. */
export function installImageUploadGuard(onBlocked: (msg: string) => void) {
  window.addEventListener("change", (e) => {
    const input = e.target as HTMLInputElement;
    if (PASSED.has(e) || !(input instanceof HTMLInputElement) || input.type !== "file") return;
    const files = Array.from(input.files ?? []);
    const images = files.filter((f) => f.type.startsWith("image/") || /\.(png|jpe?g|webp|gif|bmp|svg|ico)$/i.test(f.name));
    if (!images.length) return;
    e.stopImmediatePropagation();
    void (async () => {
      for (const f of images) {
        if (/svg/i.test(f.type) || /\.svg$/i.test(f.name)) { input.value = ""; onBlocked("SVG images are not allowed."); return; }
        const err = await checkImageFile(f);
        if (err) { input.value = ""; onBlocked(err); return; }
      }
      const again = new Event("change", { bubbles: true });
      PASSED.add(again);
      input.dispatchEvent(again);
    })();
  }, true);
}
