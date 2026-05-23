# Parse URLs like https://elpa.gnu.org/packages/archive-contents
# and extract URLs
{
  lib,
  archiveLockData,
}:
with builtins;
  {url}: let
    versionString = numbers: concatStringsSep "." (map toString numbers);

    doTangle = false;

    # builtins.break is combined with --debugger, which is only available since
    # 2.9. This can be used to check the version of Nix.
    isNix29 = builtins ? break;

    # Build a package entry from a single archive-contents row. Everything
    # here is derivable purely (version, deps, archive type+url); narHash is
    # deliberately *not* set. Leaving it out is what lets `nix flake check`
    # evaluate this without forcing a `fetchTree` against the network — the
    # narHash is filled in later, at build time, by `lock/default.nix`'s
    # `mkSrc` derivation.
    archiveEntry = elpaType: ename: value: {
      version = versionString (elemAt value 0);
      packageRequires = lib.pipe (elemAt value 1) [
        (map (ys: {
          name = elemAt ys 0;
          value = versionString (elemAt ys 1);
        }))
        listToAttrs
      ];
      archive = {
        type =
          if elpaType == "tar"
          then "tarball"
          else if elpaType == "single"
          then "file"
          else throw "Unsupported type: ${elpaType}";

        url = lib.concatStrings [
          url
          ename
          "-"
          (versionString (elemAt value 0))
          (if elpaType == "tar"
           then ".tar"
           else if elpaType == "single"
           then ".el"
           else throw "Unsupported type: ${elpaType}")
        ];
      };
      inventory = {
        inherit url;
        type = "archive";
      };
      inherit doTangle;
      # Explicit null sentinel: pure to evaluate, removed by the
      # `filterAttrs (_: v: v != null)` in `getPackageData'`. Build mode
      # only reaches `archiveEntry` via `carryExistingHash` (which overrides
      # `src` to a real `fetchTree`), so this null is fine for the lock/update
      # path that doesn't need source code at eval time.
      src = null;
    };

    # If the existing archive.lock already pins this `{url, type}` pair, we
    # already know its narHash — carry it across so we don't refetch on every
    # `nix run .#lock`. With narHash present, `src = fetchTree archive` is
    # pure and can be forced cheaply in build mode.
    carryExistingHash = ename: entry: let
      existing = archiveLockData.${ename} or null;
      matches =
        existing != null
        && existing.archive.url == entry.archive.url
        && (existing.archive.type or null) == entry.archive.type;
    in
      if matches
      then
        entry
        // {
          archive = entry.archive // {inherit (existing.archive) narHash;};
          src = fetchTree (entry.archive // {inherit (existing.archive) narHash;});
        }
      else entry;

    # Freshly-parsed archive-contents data, with every narHash deliberately
    # left out — meaningful for "update" where we want to force a refetch.
    latest = lib.pipe (lib.readPackageArchiveContents url) [
      # Before Nix 2.9, builtins.fetchTree didn't support single files,
      # so single file archives should be excluded from the list.
      (lib.filterAttrs (_: value:
        if isNix29
        then true
        else elemAt value 3 != "single"))
      (mapAttrs (ename: value:
        archiveEntry (elemAt value 3) ename value))
    ];

    # Same as `latest` but carrying any narHashes whose URL still matches the
    # existing archive.lock. Used for the "lock" mode, where we don't want to
    # churn hashes for packages whose URL hasn't changed.
    latestPreservingHashes = mapAttrs carryExistingHash latest;

    # The "build" path: every entry is taken straight from the existing
    # archive.lock, so narHash is always present and `fetchTree` is pure.
    pinned =
      mapAttrs
      (_: locked: {
        src = fetchTree locked.archive;
        inherit doTangle;
        inherit (locked) version packageRequires archive inventory;
      })
      archiveLockData;
  in
    mode:
      if mode == "update"
      # Force a refetch: no carried hashes, narHashes filled in at build time
      # by `mkSrc`. Pure to evaluate.
      then latest
      else if mode == "lock"
      # Use the freshly-parsed archive-contents data but carry existing
      # narHashes where the URL hasn't changed. New/changed entries have
      # narHash filled in at build time by `mkSrc`. Pure to evaluate.
      then latestPreservingHashes
      else
        # "build" mode: pinned entries first (pure `fetchTree`); fall back to
        # the impure `latest` for entries that haven't been locked yet.
        pinned
        // {
          _impure = latest;
        }
