{
  lib,
  flakeLockData,
}:
with builtins;
{ path, base-url }:
mode:
let
  versionString = numbers: concatStringsSep "." (map toString numbers);

  doTangle = false;

  fromEntry =
    elpaType: ename: value:
    let
      locked = flakeLockData.${ename} or null;

      impure = {
        type =
          if elpaType == "tar" then
            "tarball"
          else if elpaType == "single" then
            "file"
          else
            throw "Unsupported type: ${elpaType}";

        url = lib.concatStrings [
          base-url
          ename
          "-"
          (versionString (elemAt value 0))
          (
            if elpaType == "tar" then
              ".tar"
            else if elpaType == "single" then
              ".el"
            else
              throw "Unsupported type: ${elpaType}"
          )
        ];
      };

      # In "update" mode, we deliberately want fresh upstream URLs. In other
      # modes, we prefer the locked origin (so `fetchTree` is pure). The
      # carried `locked` value, when present, already includes `narHash`.
      origin =
        if mode == "update" then
          impure
        else if locked != null then
          locked
        else
          impure;
    in
    {
      # Locked → pure `fetchTree`. Unlocked + build mode → impure fallback
      # (requires `--impure`). Unlocked + lock/update → null so eval stays
      # pure. See melpa.nix for the same pattern.
      src =
        if origin ? narHash then
          fetchTree origin
        else if mode == "build" then
          (if mode == "build" then trace else traceVerbose)
            "Impure input for package ${ename} (in archive-contents.nix): ${toJSON origin}"
            (fetchTree origin)
        else
          null;

      origin = lib.filterAttrs (name: _: name != "narHash" && name != "lastModified") origin;

      # Version and packageRequires come directly from the parsed
      # archive-contents data — both fully pure — so `package.nix`'s fallback
      # chains short-circuit before they would otherwise reach `readFile
      # self.src/...` (which would force a fetchTree).
      version = versionString (elemAt value 0);

      packageRequires = lib.pipe (elemAt value 1) [
        (map (ys: {
          name = elemAt ys 0;
          value = versionString (elemAt ys 1);
        }))
        listToAttrs
      ];

      inventory = {
        inherit path base-url;
        type = "archive-contents";
      };

      inherit doTangle;
    };
in
lib.pipe (lib.readPackageArchiveContentsPath path) [
  (mapAttrs (ename: value: fromEntry (elemAt value 3) ename value))
]
