// Loaded by the guest's pointer and file drivers, at the input boundary.
function clearWalkBanners() {
  var shell = Application.currentApplication();
  shell.includeStandardAdditions = true;
  return Number(shell.doShellScript('/usr/bin/python3 -B "$HOME/testvm/.walk-tools/walk_banners.py"'));
}
