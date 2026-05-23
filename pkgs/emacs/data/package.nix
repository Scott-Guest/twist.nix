let
  inherit
    (builtins)
    pathExists
    hasAttr
    readFile
    attrNames
    filter
    match
    length
    head
    toJSON
    isAttrs
    isFunction
    ;
in
  {
    lib,
    linkFarm,
    defaultMainIsAscii,
    cachedMetadata,
  }: ename: mkAttrs: self: let
    attrs =
      if isAttrs mkAttrs
      then mkAttrs
      else if isFunction mkAttrs
      then mkAttrs self
      else throw "Unsupported type: ${toJSON mkAttrs}";
    # Inventories set `attrs.src = null` when the package is unpinned, so we
    # don't force `fetchTree` on an unlocked input at evaluation time. Many
    # derived fields (headers, files, …) need to read the source, so we
    # cascade `null` through to them too. `filterAttrs (_: v: v != null)` in
    # `getPackageData'` then drops the null fields from the package data,
    # which is enough to keep `nix flake check` pure when lock files are
    # complete.
    hasSrc = (attrs ? src) && (attrs.src != null);
    pkgFiles =
      if !hasSrc
      then []
      else lib.pipe self.files [
        attrNames
        (filter (filename: baseNameOf filename == ename + "-pkg.el"))
      ];
    pkgFile =
      if !hasSrc
      then null
      else if length pkgFiles != 0
      then self.src + "/${head pkgFiles}"
      else self.src + "/${ename}-pkg.el";
    #  OPTIMIZE: Reduce filesystem access
    hasPkgFile =
      hasSrc
      && (length pkgFiles != 0 || pathExists pkgFile);
    packageDesc =
      # If the package description does not specify dependencies,
      # packageRequires attribute will be null, so remove the attribute.
      if hasPkgFile
      then
        lib.warnIf (self ? ignorePkgFile) "ignorePkgFile is obsolete and does not take effect."
        (
          lib.filterAttrs (_: v: v != null)
          (lib.parsePkg (readFile pkgFile))
        )
      else {};

    metadata =
      if hasSrc && hasAttr ename cachedMetadata && cachedMetadata.${ename}.narHash == (self.src.narHash or null)
      then cachedMetadata.${ename}
      else {};

    # builtins.readFile fails when the source file contains control characters.
    # pydoc.el is an example. A workaround is to take only the first N bytes of
    # the file using `head` command and read its output. This is IFD, which
    # effectively prevents you from adding elisp packages directly to the flake
    # outputs.
    headers =
      if !hasSrc
      then {}
      else
        lib.parseElispHeaders
        (
          # Add support for an option to remove IFD.
          if self.mainIsAscii or defaultMainIsAscii
          then builtins.readFile (self.src + "/${self.mainFile}")
          else
            (lib.readFirstBytes
              # magit.el has a relatively long header, so other libraries would be shorter.
              1500
              (self.src + "/${self.mainFile}"))
        );
  in
    lib.getAttrs
    (filter (name: hasAttr name attrs) [
      "entry"
      "renames"
      "origin"
      "archive"
      "preBuild"
    ])
    attrs
    // {
      inherit ename;
      inherit (attrs) inventory doTangle;
      src =
        if !hasSrc
        then null
        # If the source is a single-file archive from ELPA or MELPA, src will be
        # a file, and not a directory, so the file should be put in a directory.
        else if ( attrs.inventory.type == "archive" && attrs.archive.type == "file" ) ||
                ( attrs.inventory.type == "archive-contents" && attrs.origin.type == "file" )
        then
          linkFarm (ename + ".el") [
            {
              name = ename + ".el";
              path = attrs.src;
            }
          ]
        else attrs.src;

      # `files` stays an attrset (empty when no src) so user-supplied
      # `inputOverrides` that do `removeAttrs super.files [...]` continue to
      # work for packages that happen to be evaluated without a source (e.g.
      # in lock/update mode for inventories that don't pin sources at eval
      # time).
      files =
        if !hasSrc
        then {}
        else attrs.files or (lib.expandMelpaRecipeFiles self.src null);

      lispFiles = lib.pipe self.files [
        # Some packages contain contributing files in a subdirectory. See slime,
        # ESS, etc. They are usually not supposed to be byte-compiled.
        (lib.filterAttrs (_: file: match "[^/]+\\.el" file != null))
        attrNames
        # *-pkg.el is not required unless you use package.el, and it makes
        # *-byte-compile fail, so exclude them. Also, a package can contain
        # *-.dir-locals.el in its distribution, but it is a lisp data file
        # *-rather than an Emacs Lisp source, which should be excluded.
        (filter (filename: !(lib.hasSuffix "-pkg.el" filename || lib.hasPrefix "." filename)))
      ];

      # `null` (rather than `throw`) when the package has no source yet, so
      # `filterAttrs (_: v: v != null)` in `getPackageData'` drops it.
      # Build mode always has a source, so it falls through to the normal
      # branch.
      mainFile =
        if !hasSrc || self.lispFiles == []
        then null
        else attrs.mainFile or (lib.findFirst
          (file: baseNameOf file == ename + ".el")
          (head self.lispFiles)
          self.lispFiles);

      # TODO: Check https://github.com/melpa/melpa/issues/2955 on the right versioning scheme
      version =
        metadata.version
        or attrs.version
        or headers.Version
        or headers.Package-Version
        or packageDesc.version
        # Set a null version if the package lacks a version header.
        or null;

      author =
        metadata.author
        or headers.Author or null;

      meta =
        metadata.meta
        or ((lib.optionalAttrs hasPkgFile {
            description = packageDesc.summary;
          })
          // (import ./headers-to-meta.nix {
            inherit lib headers;
          }));

      packageRequires =
        metadata.packageRequires
        or attrs.packageRequires
        or packageDesc.packageRequires
        or (
          if headers ? Package-Requires
          then lib.parsePackageRequireLines headers.Package-Requires
          else {}
        );
    }
