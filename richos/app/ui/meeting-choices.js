// The first-use panel and RichBrief settings use the same comparison.
// Each row names the least proactive choice that includes the behavior.
window.RichBriefChoices = (() => {
  const levels = [
    ["on-demand", "On demand"],
    ["quietly-proactive", "Quietly proactive"],
    ["proactive", "Proactive"]
  ];
  const rows = automatic => [
    ["Automatically organize meetings", 0],
    ["Search meeting history", 0],
    ["Answer questions across hundreds of meetings", 0],
    ...(automatic ? [
      ["Prepare for upcoming meetings automatically", 1],
      ["Have previous decisions and outstanding commitments ready before a call", 1]
    ] : [["Prepare a list of earlier calls before a meeting", 1]]),
    ["Warn immediately if recording fails", 0],
    ["Notify you of unintentionally missed recordings", 1],
    ...(automatic ? [["Give a daily briefing when something deserves attention", 2]] : []),
    ["Flag conflicting decisions proactively", 2]
  ];
  function add(parent, tag, text) {
    const el = document.createElement(tag);
    if (text) el.textContent = text;
    parent.append(el);
    return el;
  }
  return function compare(root, choice, save, automatic = false) {
    if (!root) return;
    const active = choice || "proactive";
    const calendar = root.dataset.calendar === "on";
    const upcoming = calendar && root.id === "bp-choices" ? window.RichCallFiling?.nextMeeting?.() : null;
    const key = JSON.stringify([choice, calendar, automatic, upcoming?.startsAt, upcoming?.title]);
    if (root.firstChild && root.dataset.choice === key) return;
    const prior = root.contains(document.activeElement) && document.activeElement.dataset.level;
    root.dataset.choice = key;
    root.replaceChildren();
    if (root.id === "bp-choices") {
      const caption = add(root, "p", "No choice is needed. ");
      caption.className = "cc-sheet-meta";
      add(caption, "b", levels.find(([key]) => key === active)[1]);
      caption.append(choice ? " is in use, by your choice." : " is in use because it is the default.");
    }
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
      const tags = add(th, "span");
      tags.className = "rb-cmp-tags";
      if (level === "proactive") add(tags, "span", "Default").className = "rb-pill";
      if (choice === level) add(tags, "span", "Your choice").className = "rb-pill is-yours";
      const pick = add(th, "button");
      pick.className = "rb-cmp-pick";
      picks.push(pick);
      pick.type = "button";
      pick.dataset.level = level;
      pick.setAttribute("aria-pressed", String(used));
      const radio = add(pick, "span");
      radio.className = "rb-radio";
      radio.setAttribute("aria-hidden", "true");
      add(pick, "b", name);
      add(pick, "small", used ? "In use" : "Use this");
      pick.onclick = async () => {
        if (choice === level || pick.disabled) return;
        for (const b of picks) b.disabled = true;
        try {
          const result = await save(level);
          if (!result || result.helpChoice !== level) throw Error();
          if (pick.isConnected) compare(root, result.helpChoice, save, automatic);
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
    for (const [text, least] of rows(automatic)) {
      const row = add(body, "tr");
      add(row, "th", text).scope = "row";
      levels.forEach(([level], index) => {
        const cell = add(row, "td");
        cell.className = index >= least ? "y" : "n";
        if (index >= least) cell.innerHTML = '<svg class="rb-ico" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 6 9 17l-5-5"/></svg>';
        add(cell, "span", index >= least ? "Yes" : "No");
        cell.classList.toggle("is-on", level === active);
      });
    }
    const status = add(root, "p");
    status.setAttribute("role", "status");
    add(root, "p", "Whatever you pick, one click still starts notes and nothing is recorded without it. Everything marked No stays available whenever you ask. Preparing for a call needs your calendar connected. You can change this any time without losing your notes.").className = "rb-cmp-p";
    if (root.id === "bp-choices") {
      const next = add(root, "section");
      next.className = "rb-next";
      next.setAttribute("aria-live","polite");
      add(next, "h2", "What this changes next");
      const meeting = upcoming;
      if (calendar && !meeting) add(next, "p", "No more calls on your calendar today.");
      else {
        const title = meeting ? new Date(meeting.startsAt).toLocaleTimeString("en-US",{hour:"numeric",minute:"2-digit"}) + " · " + meeting.title : "Call detected in Zoom.";
        const details = add(next, "p");
        add(details, "b", meeting ? "Your next call: " : "Example without a calendar");
        if (meeting) details.append(title);
        const prepares = active !== "on-demand";
        const prompt = add(next, "p", prepares ? "The prompt offers Take Notes and Earlier calls. Nothing prepared shows until you press it." :
          "The prompt offers Take Notes and Not this one, nothing else. What was said before stays one question away: ask Rich.");
        if (meeting && active === "proactive") prompt.append(" After a call, Rich may also point out a decision that replaces an earlier one.");
        const demo = add(next, "div");
        demo.className = "rb-next-demo";
        demo.setAttribute("aria-hidden", "true");
        demo.inert = true;
        demo.innerHTML = '<div class="fl-body"><img src="assets/app-icons/richbrief-128.png" width="50" height="50" alt=""><div class="fl-text"><p class="fl-app-name">RichBrief</p><p class="fl-title"></p><p class="fl-sub">Starts in 1 minute.</p><div class="fl-actions"><span class="desk-btn desk-btn--primary">Take Notes</span><span class="desk-btn">Not this one</span></div></div></div>';
        demo.querySelector(".fl-title").textContent = title;
        if (!calendar) demo.querySelector(".fl-sub").textContent = "No calendar entry.";
        if (prepares) add(demo.querySelector(".fl-actions"), "span", "Earlier calls").className = "desk-btn fl-earlier";
      }
    }
    if (prior) picks.find(b => b.dataset.level === prior)?.focus({preventScroll:true});
  };
})();
