{
  description = "Messo: a local model that acts on the world only through concione";

  inputs.sinopia.url = "github:avit-io/sinopia";
  inputs.nixpkgs.follows = "sinopia/nixpkgs";
  # Taccuino: the skills taken from others, written in .agents/skills and checked. It has no inputs.
  inputs.taccuino.url = "github:avit-io/taccuino";

  outputs = { self, nixpkgs, sinopia, taccuino }:
    let
      # ponytail: x86_64-linux only, like Sinopia and concione; genAttrs over systems when needed.
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; overlays = [ self.overlays.default ]; };

      # The skills for who works here, those of Sinopia: how code is written, and how it is changed.
      # nix run .#skills writes them in .agents/skills.
      skills = taccuino.lib.compose pkgs {
        root = ./.;
        from = { inherit (sinopia.lib.skills) good-parts law-first refactoring; };
      };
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

      # bin/messo, with curl and, if given, a concione: the one `concione.lib.gateway' made
      # with a catalog and functions.  Without it, messo finds concione on the path.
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
        # nix run .#skills → the skills of others, as flake.lock has them, in .agents/skills
        skills = skills.program;
      };

      checks.${system} = {
        # The skills in the repository are those of flake.lock.
        skills = skills.check;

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
