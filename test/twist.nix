{
  pkgs,
  emacsPackage,
  inputs,
  initialLibraries ? null,
}:
{
  inherit pkgs;
  # Use nix-emacs-ci which is more lightweight than a regular build
  inherit emacsPackage;
  # In an actual configuration, you would use this:
  # emacs = pkgs.emacsPgtkGcc.overrideAttrs (_: { version = "29.0.50"; });
  initFiles = [
    ./init.el
  ];
  lockDir = ./lock;
  inherit initialLibraries;
  registries = [
    {
      type = "elpa";
      path = inputs.gnu-elpa.outPath + "/elpa-packages";
      core-src = emacsPackage.src;
      auto-sync-only = true;
    }
    {
      name = "melpa";
      type = "melpa";
      path = inputs.melpa.outPath + "/recipes";
      # Pure source of version + packageRequires for MELPA packages, so
      # transitive deps can be walked without fetching package sources at
      # evaluation time. Eliminates the two-pass bootstrap.
      archive-contents-path = inputs.melpa-archive.outPath;
    }
    {
      type = "elpa";
      path = inputs.nongnu.outPath + "/elpa-packages";
    }
    {
      name = "gnu";
      type = "archive-contents";
      path = inputs.gnu-elpa-archive.outPath;
      base-url = "https://raw.githubusercontent.com/d12frosted/elpa-mirror/master/gnu/";
    }
    {
      name = "emacsmirror";
      type = "gitmodules";
      path = inputs.epkgs.outPath + "/.gitmodules";
    }
  ];
  inputOverrides = {
    bbdb = _: super: {
      files = builtins.removeAttrs super.files [
        "bbdb-notmuch.el"
        "bbdb-vm.el"
        "bbdb-vm-aux.el"
      ];
    };
    tramp = _: _: {
      # Use a mirror repository, because savannah.gnu.org is often down
      origin = {
        type = "github";
        owner = "emacs-straight";
        repo = "tramp";
        ref = "master";
      };
    };
  };
  postCommandOnGeneratingLockDir = ''
    touch test/lock-success
  '';
}
