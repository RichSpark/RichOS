// The first-use panel and RichBrief settings use the same comparison.
// Each row names the least proactive choice that includes the behavior.
window.RichBriefChoices = (() => {
  const levels = [
    ["on-demand", "On demand"],
    ["quietly-proactive", "Quietly proactive"],
    ["proactive", "Proactive"]
  ];
  const rows = [
    ["Automatically organize meetings", 0],
    ["Search meeting history", 0],
    ["Answer questions across hundreds of meetings", 0],
    ["Prepare a list of earlier calls before a meeting", 1],
    ["Warn immediately if recording fails", 0]
  ];
  function add(parent, tag, text) {
    const el = document.createElement(tag);
    if (text) el.textContent = text;
    parent.append(el);
    return el;
  }
  return function compare(root, choice, save) {
    if (!root) return;
    const active = choice || "proactive";
    if (root.firstChild && root.dataset.choice === (choice || "")) return;
    const prior = root.contains(document.activeElement) && document.activeElement.dataset.level;
    root.dataset.choice = choice || "";
    root.replaceChildren();
    const table = add(root, "table");
    table.className = "rb-cmp";
    table.setAttribute("aria-label", "How Rich handles your meetings");
    const head = add(add(table, "thead"), "tr");
    add(head, "td");
    const picks = [];
    for (const [level, name] of levels) {
      const th = add(head, "th");
      th.scope = "col";
      const used = active === level;
      th.classList.toggle("is-on", used);
      const tags = add(th, "div");
      if (level === "proactive") add(tags, "span", "Default");
      if (choice === level) add(tags, "span", "Your choice");
      const pick = add(th, "button");
      picks.push(pick);
      pick.type = "button";
      pick.dataset.level = level;
      pick.setAttribute("aria-pressed", String(used));
      add(pick, "b", name);
      add(pick, "span", used ? "In use" : "Use this");
      pick.onclick = async () => {
        if (choice === level || pick.disabled) return;
        for (const b of picks) b.disabled = true;
        try {
          const result = await save(level);
          if (!result || result.helpChoice !== level) throw Error();
          if (pick.isConnected) compare(root, result.helpChoice, save);
        } catch (_) {
          if (pick.isConnected) {
            for (const b of picks) b.disabled = false;
            status.textContent = "Your choice couldn’t be saved. Try again.";
            pick.focus({preventScroll:true});
          }
        }
      };
    }
    const body = add(table, "tbody");
    for (const [text, least] of rows) {
      const row = add(body, "tr");
      add(row, "th", text).scope = "row";
      levels.forEach(([level], index) => {
        const cell = add(row, "td", index >= least ? "Yes" : "No");
        cell.classList.toggle("is-on", level === active);
      });
    }
    const status = add(root, "p");
    status.setAttribute("role", "status");
    add(root, "p", "One click starts notes and nothing is recorded without it. You can always ask Rich about previous calls. Preparing for a call needs a connected calendar. You can change this any time without losing your notes.");
    if (prior) picks.find(b => b.dataset.level === prior)?.focus({preventScroll:true});
  };
})();
