{
  lib,
  stdenvNoCC,
  nixfmt,
  jq,
  coreutils,
  git,
  nix,
  cacert,
  writeShellApplication,
}:
let
  inherit (builtins) toJSON mapAttrs;

  # A derivation whose output is a directory containing some combination of
  # `flake.nix`, `archive.lock`, and `metadata.json`, computed from a resolved
  # package set.
  #
  # Constructing this derivation is **pure** when the package set is fully
  # pinned: every `fetchTree` call that gets forced has a known narHash, so no
  # network access is required at evaluation time. Archive entries that don't
  # yet have a narHash (newly-added packages, or "update" mode) carry only
  # `{type, url}` at eval time, and the build phase fetches and hashes them
  # impurely. `nix flake check` therefore only has to compute a drvPath.
  mkSrc =
    {
      packageInputs,
      flakeNix ? false,
      archiveLock ? false,
      metadataJson ? false,
    }:
    assert (flakeNix || archiveLock);
    let
      # archive-lock template: like the final archive.lock, but entries may
      # legally lack `archive.narHash`. The build phase fills those in.
      archiveLockTemplate = lib.pipe packageInputs [
        (lib.filterAttrs (_: attrs: attrs ? archive))
        (mapAttrs (_:
          lib.getAttrs [
            "version"
            "archive"
            "packageRequires"
            "inventory"
          ]))
      ];

      # True iff any archive entry is missing a narHash and therefore needs a
      # network fetch at build time. When false, the build is fully pure.
      needsFetching =
        lib.any
        (entry: ! (entry.archive ? narHash))
        (lib.attrValues archiveLockTemplate);

      packageMetadata =
        mapAttrs (name: attrs: {
          inherit (attrs.src) narHash;
          inherit (attrs) version packageRequires meta;
          # There can be packages that lack Author header, so set null in that case.
          author =
            attrs.author
            or (builtins.trace "Warning: Package ${name} lacks Author header. This still works, but it is considered a bad practice." null);
        })
        packageInputs;

      flakeNixData = lib.toNix {
        description = "THIS IS AN AUTO-GENERATED FILE. PLEASE DON'T EDIT IT MANUALLY.";
        inputs = lib.pipe packageInputs [
          (lib.filterAttrs (_: attrs: attrs ? origin))
          (lib.mapAttrs (_: {origin, ...}: origin // {flake = false;}))
        ];
        outputs = _: {};
      };

      data = {
        flakeNix = flakeNixData;
        archiveLock = toJSON archiveLockTemplate;
        metadataJson = toJSON packageMetadata;
      };

      passAsFile =
        lib.optional flakeNix "flakeNix"
        ++ lib.optional archiveLock "archiveLock"
        ++ lib.optional metadataJson "metadataJson";

      # HACK: Use sed to convert JSON to Nix.
      # It would be better to use nix-eval/nix-instantiate, but nested Nix
      # in a build phase is awkward.
      generateFlakeNix = ''
        sed -e 's/<LAMBDA>/{ ... }: { }/' "$flakeNixPath" > "$out/flake.nix"
        nixfmt "$out/flake.nix"
      '';

      # Read the template, fetch narHashes for any entries missing one, and
      # write the completed archive.lock.
      generateArchiveLock = ''
        cp "$archiveLockPath" "$out/archive.lock"

        missing=$(jq -r '
          to_entries
          | map(select(.value.archive | has("narHash") | not))
          | .[] | [.key, .value.archive.type, .value.archive.url] | @tsv
        ' "$out/archive.lock")

        if [[ -n "$missing" ]]; then
          while IFS=$'\t' read -r ename type url; do
            [[ -z "$ename" ]] && continue
            echo >&2 "Fetching narHash for $ename: $url"
            if [[ "$type" = "tarball" ]]; then
              hashB32=$(nix-prefetch-url --unpack --type sha256 "$url")
            else
              hashB32=$(nix-prefetch-url --type sha256 "$url")
            fi
            sri=$(nix --extra-experimental-features nix-command \
                    hash to-sri --type sha256 "$hashB32")
            tmp=$(mktemp)
            jq --arg ename "$ename" --arg sri "$sri" \
              '.[$ename].archive.narHash = $sri' \
              "$out/archive.lock" > "$tmp"
            mv "$tmp" "$out/archive.lock"
          done <<< "$missing"
        fi

        tmp=$(mktemp)
        jq -S . "$out/archive.lock" > "$tmp"
        mv "$tmp" "$out/archive.lock"
      '';

      generateMetadataJson = ''
        jq -S . "$metadataJsonPath" > "$out/metadata.json"
      '';
    in
    stdenvNoCC.mkDerivation (
      {
        name = "emacs-twist-lock";
        dontUnpack = true;
        dontConfigure = true;
        dontInstall = true;
        nativeBuildInputs =
          [
            coreutils
            jq
            nixfmt
          ]
          ++ lib.optionals needsFetching [nix cacert];
        inherit passAsFile;
        # Network access is required only when there are entries to fetch.
        # Impure derivations need the `impure-derivations` experimental
        # feature and `--impure` to be built, but they remain pure to
        # evaluate — `nix flake check` only computes drvPath.
        __impure = needsFetching;
        SSL_CERT_FILE = lib.optionalString needsFetching "${cacert}/etc/ssl/certs/ca-bundle.crt";
        buildPhase = ''
          runHook preBuild
          mkdir -p "$out"
          ${lib.optionalString flakeNix generateFlakeNix}
          ${lib.optionalString archiveLock generateArchiveLock}
          ${lib.optionalString metadataJson generateMetadataJson}
          runHook postBuild
        '';
      }
      // lib.getAttrs passAsFile data
    );

  # A flake `app` whose program is a one-line shell wrapper that installs the
  # contents of a lock-source derivation into a user-supplied directory. The
  # derivation is referenced via standard Nix antiquotation; `nix flake check`
  # only has to evaluate its drvPath (pure when lock files are up to date),
  # and the actual build (which may need `--impure` for network access) is
  # deferred until the user runs the app.
  mkApp =
    {
      srcDrv,
      outDir,
      postCommand ? null,
    }:
    {
      type = "app";
      program = "${writeShellApplication {
        name = "emacs-twist-lock-app";
        runtimeInputs = [
          coreutils
          git
        ];
        text = ''
          shopt -s nullglob
          outDir=${lib.escapeShellArg outDir}

          if [[ ! -d "$outDir" ]]; then
            echo >&2 "Error: directory $outDir does not exist."
            echo >&2 "Did you run the app from outside the source repository?"
            echo >&2 "If this is intentional, create the directory in advance."
            exit 1
          fi

          if ! git -C "$outDir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
            echo >&2 "Error: $outDir is not inside a Git working tree."
            echo >&2 "nix flake operations require generated files to be tracked by Git."
            exit 1
          fi

          for f in ${srcDrv}/*.*; do
            base=$(basename -- "$f")
            install -m 644 -- "$f" "$outDir/$base"
            ( cd "$outDir" && git add -- "$base" )
          done

          ${lib.optionalString (postCommand != null) ''
            ( cd "$outDir" && ${postCommand} )
            # Stage any new/modified files produced by the post-command
            # (typically a fresh flake.lock from `nix flake lock`).
            ( cd "$outDir" && git add -A . )
          ''}
        '';
      }}/bin/emacs-twist-lock-app";
    };

  # A standalone writer script that copies a pre-built lock-source derivation
  # into a user-supplied directory. Intended for `nix run
  # .#emacs.generateLockDir -- ./somewhere` style use, where the user wants a
  # CLI that accepts the target directory as an argument.
  mkWriterScript =
    {
      src,
      postCommandOnGeneratingLockDir,
    }:
    writeShellApplication {
      name = "emacs-twist-write-lock";
      runtimeInputs = [coreutils];
      text =
        builtins.replaceStrings [
          "@lockSrcDir@"
          "@postCommand@"
        ] [
          src.outPath
          (lib.optionalString (builtins.isString postCommandOnGeneratingLockDir) ''
            ( cd "$outDir" && cd "$(git rev-parse --show-toplevel)" &&
              ( ${postCommandOnGeneratingLockDir} )
            )
          '')
        ]
        (builtins.readFile ./write-lock-2.bash);
    };
in
{
  inherit mkSrc mkApp mkWriterScript;
}
