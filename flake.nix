{
  description = "Messo: a local model that acts on the world only through concione";

  inputs.sinopia.url = "github:avit-io/sinopia";
  inputs.nixpkgs.follows = "sinopia/nixpkgs";

  outputs = { self, nixpkgs, sinopia }:
    let
      # ponytail: x86_64-linux only, like Sinopia and concione; genAttrs over systems when needed.
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; overlays = [ self.overlays.default ]; };
    in
    {
      # Messo as a package of every Emacs: (require 'messo), and M-x messo.
      overlays.default = nixpkgs.lib.composeExtensions sinopia.overlays.default (final: prev: {
        emacsPackagesFor = emacs: (prev.emacsPackagesFor emacs).overrideScope (efinal: eprev: {
          messo = efinal.trivialBuild {
            pname = "messo";
            version = "0.1.0";
            src = ./lisp;
            packageRequires = [ efinal.sinopia ];
          };
        });
      });

      # The Emacs that has messo, for the pkgs of the caller.
      lib.emacs = pkgs:
        (pkgs.extend self.overlays.default).emacs-nox.pkgs.withPackages (epkgs: [ epkgs.messo ]);

      # bin/messo, with curl and, if given, a concione: the one `concione.lib.concione' made
      # with a catalog and compositions.  Without it, messo finds concione on the path.
      lib.messo = pkgs: { concione ? null }:
        sinopia.lib.giornata pkgs {
          name = "messo";
          runtimeInputs = [ pkgs.curl ] ++ pkgs.lib.optional (concione != null) concione;
          loadPath = [ ./lisp ];
          script = ./bin/messo.el;
        };

      packages.${system} = {
        default = self.lib.messo pkgs { };
        emacs = pkgs.emacs-nox.pkgs.messo;
      };

      checks.${system} = {
        # No warning is let through, and the laws as tests.
        lisp = pkgs.runCommand "messo-test-lisp"
          { nativeBuildInputs = [ (self.lib.emacs pkgs) ]; } ''
          export HOME=$TMPDIR
          cp -r ${./lisp} lisp && cp -r ${./test} test && chmod -R u+w .
          emacs --batch -Q -L lisp --eval '(setq byte-compile-error-on-warn t)' \
            -f batch-byte-compile lisp/*.el
          rm -f lisp/*.elc
          emacs --batch -Q -L lisp -l test/messo-test.el -f ert-run-tests-batch-and-exit
          touch $out
        '';

        # The script answers a wrong call with its usage, and 2.
        app = pkgs.runCommand "messo-test-app" { nativeBuildInputs = [ self.packages.${system}.default ]; } ''
          export HOME=$TMPDIR
          code=0
          messo --approve --refuse 2> err || code=$?
          test "$code" = 2
          grep -q '^usage: messo' err
          touch $out
        '';
      };

      devShells.${system}.default = pkgs.mkShell { packages = [ (self.lib.emacs pkgs) pkgs.gnumake pkgs.curl ]; };

      formatter.${system} = pkgs.nixpkgs-fmt;
    };
}
