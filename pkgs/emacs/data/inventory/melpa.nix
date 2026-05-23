{
  lib,
  flakeLockData,
}:
with builtins; let
  versionString = numbers: concatStringsSep "." (map toString numbers);

  # When the MELPA archive-contents file is available, take `version` and
  # `packageRequires` from it. Both are pure, so `package.nix`'s fallback
  # chains short-circuit before they reach a `readFile self.src/...` call —
  # which means the package can be enumerated with its transitive deps walked
  # even when its source hasn't been pinned in flake.lock yet. This
  # eliminates the two-pass bootstrap that would otherwise be needed when
  # adding a new MELPA package.
  metadataFromArchive = archiveContents: ename: let
    entry = archiveContents.${ename} or null;
  in
    if entry == null
    then {}
    else entry;

  fromEntry = verbose: mode: archiveContents: inventory: {ename, ...} @ entry: self:
    {
      # Locked → pure `fetchTree`. Unlocked + build mode → fall back to
      # impure fetch (requires `--impure`). Unlocked + lock/update → null so
      # `nix flake check` stays pure. `filterAttrs (_: v: v != null)` in
      # `getPackageData'` drops the null when src isn't available.
      src =
        if hasAttr ename flakeLockData
        then fetchTree flakeLockData.${ename}
        else if mode == "build"
        then
          (if verbose then trace else traceVerbose)
          "Impure input for package ${ename} (in melpa.nix): ${toJSON self.origin}"
          (fetchTree self.origin)
        else null;
      doTangle = true;
      files =
        if self.src == null
        then null
        else lib.expandMelpaRecipeFiles self.src (entry.files or null);
      origin = lib.flakeRefAttrsFromMelpaRecipe entry;
      inventory = inventory // {inherit entry;};
    }
    // metadataFromArchive archiveContents ename;
in
  {path, archive-contents-path ? null, ...}: let
    inventory = {
      type = "melpa";
      inherit path;
    };
    archiveContents =
      if archive-contents-path == null
      then {}
      else lib.readMelpaArchiveContentsPath archive-contents-path;
  in
    mode:
      lib.pipe (readDir path) [
        (lib.filterAttrs (_: type: type == "regular"))
        (mapAttrs
          (ename: _: (fromEntry
            (mode == "build")
            mode
            archiveContents
            inventory (lib.parseMelpaRecipe (readFile (path + "/${ename}"))))))
      ]
