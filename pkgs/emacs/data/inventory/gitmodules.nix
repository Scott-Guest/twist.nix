{
  lib,
  flakeLockData,
}:
with builtins;
  {path}: mode:
    lib.pipe (lib.readGitModulesFile path) [
      (mapAttrs (ename: origin: self: {
        # Locked → pure `fetchTree`. Unlocked + build mode → impure fallback.
        # Unlocked + lock/update → null. See melpa.nix for the same pattern.
        src =
          if hasAttr ename flakeLockData
          then fetchTree flakeLockData.${ename}
          else if mode == "build"
          then
            (if mode == "build" then trace else traceVerbose)
            "Impure input for package ${ename} (in gitmodules.nix): ${toJSON self.origin}"
            (fetchTree self.origin)
          else null;
        doTangle = false;
        files =
          if self.src == null
          then null
          else lib.expandMelpaRecipeFiles self.src null;
        inherit origin;
        inventory = {
          type = "gitmodules";
          inherit path;
        };
      }))
    ]
