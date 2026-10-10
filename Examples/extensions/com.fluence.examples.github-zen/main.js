// Example extension: uses the network permission. fetch() returns a Promise, and so can run().
// "hosts" in manifest.json limits it to api.github.com; any other address is refused.
async function run(query, command) {
  try {
    const response = await fetch("https://api.github.com/zen");
    if (!response.ok) {
      return { title: "GitHub answered " + response.status, items: [] };
    }
    const quote = await response.text();
    return {
      title: "Press return to copy",
      items: [{ id: "zen", title: quote, subtitle: "From api.github.com/zen", icon: "quote.bubble",
                action: { type: "copy", text: quote } }],
    };
  } catch (error) {
    return { title: "Couldn't reach GitHub: " + error.message, items: [] };
  }
}
