# Read MELPA's archive-contents file using only Nix string builtins (no
# recursive parser), so it scales to MELPA's 2.5MB+ size without overflowing
# the evaluator stack — which is what `fromElisp` would do.
#
# Relies on MELPA emitting one entry per line, like:
#
#   (1
#    (0blayout . [(20190703 527) nil "Layout..." tar (...)])
#    (0x0 . [(20230823 2214) ((emacs (26 1))) "..." tar (...)])
#    ...)
#
# The header (`(1`) and footer (`)`) lines are silently skipped. Each entry's
# body is parsed lazily on attribute access, so the indexing pass over the
# whole file only forces the per-line ename regex below — not the full parse
# of every entry's body. A typical lookup is one regex match against a single
# ~300-byte string.
{
  lib,
}:
let
  inherit (builtins) match readFile split filter elemAt isString;
  inherit (lib)
    splitString
    listToAttrs
    concatStringsSep
    removePrefix
    removeSuffix
    ;

  versionString = vs:
    concatStringsSep "." (filter (s: s != "") (splitString " " vs));

  # Parse a single dep "name (a b c"  ->  { name = name; value = "a.b.c"; }
  parseDep = part:
    let
      m = match "([a-zA-Z0-9._+-]+) \\(([0-9 ]*).*" part;
    in
      if m == null then null
      else {
        name = elemAt m 0;
        value = versionString (elemAt m 1);
      };

  # Parse the deps portion of an entry: "nil" or "((dep1 (v)) (dep2 (v))...)"
  parseDeps = depsStr:
    if depsStr == "nil" || depsStr == "()"
    then {}
    else let
      # Strip the OUTER list parens, leaving "(dep1 (v)) (dep2 (v)) ..."
      stripped = removePrefix "(" (removeSuffix ")" depsStr);
      # Each dep is "(name (ver))". Split on the inter-dep boundary ") (".
      rawParts = splitString ") (" stripped;
      # After the split, the first part still has its leading "(" but the
      # rest have lost it. Normalise.
      parts =
        if rawParts == []
        then []
        else
          [(removePrefix "(" (elemAt rawParts 0))]
          ++ lib.drop 1 rawParts;
      deps = filter (x: x != null) (map parseDep parts);
    in
      listToAttrs deps;

  # Parse the body of an entry (everything inside `[...]`):
  #   "(VERSION) DEPS \"DESC\" TYPE EXTRAS"
  # where DEPS is `nil` or `(...)`. The `[^"]*` in the deps alternative is
  # safe because the description is the first quoted string in the body, so
  # the deps group can't accidentally swallow it.
  parseEntryBody = body:
    let
      m = match "\\(([0-9 ]+)\\) (nil|\\([^\"]*\\)) \"([^\"]*)\" ([a-zA-Z-]+).*" body;
    in
      if m == null then null
      else {
        version = versionString (elemAt m 0);
        packageRequires = parseDeps (elemAt m 1);
      };

  # Parse one line: " (ename . [body])". Returns {name; value;} or null for
  # the header/footer lines. Note that Nix's POSIX ERE rejects `\]` outside
  # a character class — `]` outside a class is already literal — so the
  # closing bracket is written bare.
  parseLine = line:
    let
      m = match " *\\(([a-zA-Z0-9._+-]+) \\. \\[(.+)]\\) *" line;
    in
      if m == null then null
      else {
        name = elemAt m 0;
        value = parseEntryBody (elemAt m 1);
      };
in
  path:
  let
    lines = filter isString (split "\n" (readFile path));
    entries = filter (x: x != null) (map parseLine lines);
  in
    listToAttrs entries
