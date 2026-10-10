// Example extension: uses the clipboard.read and storage permissions.
// It counts things in the text you type (or in the clipboard if you type nothing)
// and remembers how many times it has been used.
function run(query, command) {
  const text = query || clipboard.readText() || "";
  if (!text) return { title: "Type some text, or copy some first", items: [] };

  const runs = (storage.get("runs") || 0) + 1;
  storage.set("runs", runs);
  storage.set("last", text.slice(0, 200));

  const words = text.trim().split(/\s+/).filter(Boolean).length;
  const lines = text.split(/\r?\n/).length;
  const characters = Array.from(text).length;
  const minutes = Math.max(1, Math.round(words / 230));
  const rows = [
    ["words", "Words", String(words)],
    ["characters", "Characters", String(characters)],
    ["lines", "Lines", String(lines)],
    ["reading", "Reading time", minutes + (minutes === 1 ? " minute" : " minutes")],
  ];
  return {
    title: query ? "Press return to copy" : "From the clipboard · used " + runs + " times",
    items: rows.map(([id, label, value]) => ({
      id, title: value, subtitle: label, icon: "number",
      action: { type: "copy", text: value },
    })),
  };
}
