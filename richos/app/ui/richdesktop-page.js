// RichDesktop's round 116 page uses the same preferences as its native Settings.
(() => {
  "use strict";

  const bridge = window.RichBridge;
  const rail = window.RichNavRail;
  const $ = (id) => document.getElementById(id);
  const page = $("richdesktop-page");
  if (!bridge || !rail || !page) return;

  const status = $("dp-saved");
  const switches = [...page.querySelectorAll("[data-dp-setting]")];
  const levels = [...page.querySelectorAll("[data-sens]")];
  let current = null;
  let busy = false;

  function enabled(option) {
    return option === "startAtLogin" ? current?.loginStatus === "enabled" : !!current?.[option];
  }

  function paint() {
    for (const button of switches) {
      button.disabled = !current;
      button.setAttribute("aria-disabled", String(busy));
      button.setAttribute("aria-checked", String(enabled(button.dataset.dpSetting)));
    }
    for (const button of levels) {
      button.disabled = !current;
      button.setAttribute("aria-disabled", String(busy));
      button.setAttribute("aria-pressed", String(current?.wheelSensitivity === button.dataset.sens));
    }
    $("always-sum").textContent = current?.alwaysOn
      ? "On. Keeps running when RichOS is quit."
      : "Off. Runs only when you open RichDesktop.";
    $("login-sum").textContent = current?.loginStatus === "requiresApproval"
      ? "Allow RichDesktop in System Settings under Login Items."
      : enabled("startAtLogin")
        ? "On. Starts when you log in to your Mac."
        : current?.alwaysOn
          ? "Off. After a restart, starts with RichOS."
          : "Off. Turns on with Always on.";
    $("prev-sum").textContent = current?.windowPreviews
      ? "Windows on the canvas show what is in them. Uses the Mac’s Screen Recording permission."
      : "Off: windows on the canvas show as their app icons, with their names.";
    $("rev-sum").textContent = current?.reverseWheel
      ? "Roll the wheel toward you to step in."
      : "Roll the wheel away from you to step in.";
  }

  async function settings(change = null) {
    if (busy) return;
    busy = true;
    paint();
    if (change) status.textContent = "";
    page.removeAttribute("data-login-follows");
    try {
      const wasAtLogin = enabled("startAtLogin");
      current = await bridge.invoke("richdesktop_settings", { change });
      if (change?.option === "alwaysOn" && !wasAtLogin && enabled("startAtLogin")) {
        page.setAttribute("data-login-follows", "");
      }
      if (change || status.classList.contains("is-error")) {
        status.classList.remove("is-error");
        status.textContent = change ? "Saved." : "";
      }
    } catch (error) {
      status.classList.add("is-error");
      status.textContent = String(error);
    } finally {
      busy = false;
      paint();
    }
  }

  function open(settings = false) {
    bridge.invoke("richdesktop_open", { settings }).catch((error) => window.RichSettings?.toast(String(error)));
  }

  $("dp-open").addEventListener("click", () => open());
  $("dp-settings").addEventListener("click", () => open(true));
  for (const button of switches) {
    const option = button.dataset.dpSetting;
    button.addEventListener("click", () => settings({ option, value: !enabled(option) }));
  }
  for (const button of levels) {
    button.addEventListener("click", () => settings({ option: "wheelSensitivity", value: button.dataset.sens }));
  }
  window.addEventListener("focus", () => { if (!page.hidden) settings(); });
  bridge.invoke("richdesktop_available", {}).then((installed) => {
    if (!installed) return;
    rail.registerToolPage("richdesktop", "RichDesktop", page, { onShow: () => settings() });
    $("nr-richdesktop").hidden = false;
  }).catch(() => {});
})();
