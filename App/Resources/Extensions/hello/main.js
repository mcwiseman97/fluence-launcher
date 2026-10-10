// Sample extension. Define a global run(query, command) that returns a plain object;
// the launcher renders it with native views. This one asks for the clipboard.read permission
// in manifest.json, and has two commands: "transform" and "slug".
function run(query, command) {
  const text = query || clipboard.readText() || "";
  if (!text) {
    return { title: "Type something, or copy text first", items: [] };
  }
  console.log(command, "on", text.length, "characters");

  if (command === "slug") {
    const slug = text.toLowerCase().normalize("NFKD").replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "");
    return {
      title: query ? "Press return to copy" : "From clipboard",
      items: [{ id: "slug", title: slug, subtitle: "Slug", icon: "link", action: { type: "copy", text: slug } }],
    };
  }

  const variants = [
    ["upper", "Uppercase", text.toUpperCase()],
    ["lower", "Lowercase", text.toLowerCase()],
    ["reverse", "Reversed", Array.from(text).reverse().join("")],
    ["count", "Character count", String(Array.from(text).length)],
  ];
  return {
    title: query ? "Press return to copy" : "From clipboard",
    items: variants.map(([id, label, value]) => ({
      id,
      title: value,
      subtitle: label,
      icon: "doc.on.doc",
      action: { type: "copy", text: value },
    })),
  };
}
