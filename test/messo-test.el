;;; messo-test.el --- The laws of messo, as tests  -*- lexical-binding: t; -*-

;;; Commentary:
;; With no world: the model answers from a list, concione from what it is asked, and the files
;; are an alist.  Nothing is run.
;;   make test, or nix flake check

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'messo)

;;;; A world

(defconst messo-test--verbs-text
  (concat
   "(verb shop/build (:name \"build\" :interface \"1.0\" :autonomy write :asks ((version string)) :gives string))\n"
   "(verb shop/login (:name \"login\" :interface \"1.0\" :autonomy read :asks ((to string) (access string :secret t))))\n"
   "(verb shop/old (wrong \"speaks interface \\\"0.9\\\", and this gateway 1\"))\n"
   "(verb shop/version (:name \"version\" :interface \"1.0\" :autonomy read :asks ((env string)) :gives string))\n")
  "What concione says of the verbs of shop.")

(defun messo-test--verbs ()
  "The verbs of shop, asked at main, as messo keeps them."
  (seq-keep (lambda (line)
              (pcase line (`(verb ,name ,(and interface (guard (plistp interface))))
                           (list name (plist-put interface :at "main")))))
            (messo--read-lines messo-test--verbs-text)))

(defun messo-test--concione (args)
  "What the fake concione answers to ARGS."
  (pcase args
    ('("(catalog)")
     (sinopia-ok (concat "(object shop \"git+ssh://git.example/shop\")\n"
                         "(cl-defun ship (&key service env) \"Ship the last commit of the branch of ENV.\")\n"
                         "(cl-defun greet (&key name (greeting \"hello\")) \"Greet.\")\n"
                         "(cl-defun all (&rest xs) \"All.\")\n")))
    ('("(verbs shop :at \"main\")") (sinopia-ok messo-test--verbs-text))
    ('("--dry-run" "(shop/version :at \"main\" :env \"staging\")")
     (sinopia-ok "(step (shop/version :env \"staging\") (at \"0000000000000000000000000000000000000000\") (answered \"1.0\"))\n"))
    ('("--dry-run" "(shop/version :at \"main\" :env \"moon\")")
     (sinopia-err '(exit 1 "" "no moon\n")))
    ('("--dry-run" "(shop/build :at \"main\" :version \"1.0\")")
     (sinopia-ok "(step (shop/build :version \"1.0\") (at \"0000000000000000000000000000000000000000\") (predicted \"shop:1.0\"))\n"))
    ('("--dry-run" "(shop/build :at \"main\" :version \"2.0\")")
     ;; Dry, after a change concione cannot see further: (unpredictable), and 3.
     (sinopia-err '(exit 3 "(step (shop/build :version \"2.0\") (at \"0000000000000000000000000000000000000000\") (unpredictable))\n" "")))
    ('("--yes" "(shop/build :at \"main\" :version \"1.0\")")
     (sinopia-ok "(step (shop/build :version \"1.0\") (at \"0000000000000000000000000000000000000000\") (answered \"shop:1.0\"))\n"))
    (_ (sinopia-err (list 'no-answer args)))))

(defvar messo-test--requests nil
  "The requests the model was given, the last first.")

(defun messo-test--run (plan answers &optional files)
  "What PLAN means: (OUT ERR CODE FILES).
The model writes ANSWERS, one a request, in order; FILES are there before."
  (setq messo-test--requests nil)
  (let ((answers answers))
    (sinopia-effect--fold
     plan
     files
     (lambda (files path)
       (let ((file (assoc path files)))
         (if file (sinopia-ok (cdr file)) (sinopia-err (list 'file-missing path)))))
     (lambda (files path text) (cons (cons path text) (seq-remove (lambda (file) (equal (car file) path)) files)))
     (lambda (_files command &optional _emit _told)
       (pcase command
         (`(input ,secret ("curl" . ,_))
          (push (json-parse-string (sinopia-secret-text secret) :object-type 'alist) messo-test--requests)
          (if answers
              (sinopia-ok (json-serialize `((content . ,(pop answers)) (stop . t))))
            (sinopia-err '(exit 7 "" "connection refused\n"))))
         (`("concione" . ,args) (messo-test--concione args))
         (_ (sinopia-err (list 'no-answer command)))))
     ;; No person is there: a question reads as no one answering.
     (lambda (files) (cons (sinopia-err 'no-person) files))
     #'ignore)))

(defconst messo-test--options
  '(:server "http://127.0.0.1:8080" :concione "concione" :session "/s.eld" :turns 6
    :at (("shop" . "main")))
  "The options of the calls of the tests.")

(defun messo-test--options (&rest more)
  "The options of the tests, with MORE."
  (append more (copy-sequence messo-test--options)))

(defun messo-test--session (files)
  "The session in FILES."
  (car (read-from-string (cdr (assoc "/s.eld" files)))))

(defun messo-test--prompt (n)
  "The prompt of the Nth request the model was given, from 0."
  (alist-get 'prompt (nth n (reverse messo-test--requests))))

;;;; The grammar

(ert-deftest messo-the-grammar-says-only-the-messages-that-concione-answers ()
  (should (equal (messo-grammar '((shop/version (:autonomy read :at "main" :asks ((env string)))))
                                '((greet (&key name (greeting "hello")) "Greet.")))
                 (concat "root ::= message\n"
                         "message ::= say | ask | verb-0 | function-0\n"
                         "verb-0 ::= \"(shop/version :at \\\"main\\\"\" \" :env \" string \")\"\n"
                         "function-0 ::= \"(greet\" \" :name \" string (\" :greeting \" string)? \")\"\n"
                         "say ::= \"(say \" string \")\"\n"
                         "ask ::= \"(ask \" string \")\"\n"
                         "string ::= \"\\\"\" char* \"\\\"\"\n"
                         "char ::= [^\"\\\\\\x7F\\x00-\\x1F] | \"\\\\\" [\"\\\\nt]\n"
                         "char-nonl ::= [^\"\\\\\\x7F\\x00-\\x1F] | \"\\\\\" [\"\\\\t]\n"
                         "char-nested ::= [^\"\\\\\\x7F\\x00-\\x1F]\n"
                         "think ::= \"<think>\" [^<]* \"</think>\" [ \\n]*"))))

(ert-deftest messo-what-a-model-cannot-send-is-not-in-the-grammar ()
  (let* ((verbs (messo-test--verbs))
         (grammar (messo-grammar verbs '((all (&rest xs) "All.") (ship (&key service env) "Ship.")) t)))
    ;; Not the verb with a secret word, nor the one concione does not speak to, nor &rest.
    (should-not (string-search "shop/login" grammar))
    (should-not (string-search "shop/old" grammar))
    (should-not (string-search "(all" grammar))
    (should (string-search "\"(shop/build :at \\\"main\\\"\" \" :version \" string \")\"" grammar))
    (should (string-search "\"(ship\" \" :service \" string \" :env \" string \")\"" grammar))
    (should (string-prefix-p "root ::= think message\n" grammar)))
  (should (string-search "message ::= say | ask\n" (messo-grammar nil nil))))

(ert-deftest messo-a-name-is-a-literal-of-gbnf ()
  (should (equal (messo-grammar--literal "a\"b\\c") "\"a\\\"b\\\\c\"")))

;;;; Shapes

(defconst messo-test--typed
  '(shop/deploy (:autonomy write :at "main"
                 :asks ((env environment) (what target) (replicas nat) (note string :doc "a note"))
                 :types ((environment (staging) (prod))
                         (target (branch (name string)) (commit (rev commit)))
                         (commit :string (= 40 (any "0-9a-f"))))))
  "A verb whose words have types.")

(ert-deftest messo-the-grammar-keeps-each-value-to-its-type ()
  (let ((grammar (messo-grammar (list messo-test--typed) nil)))
    (should (string-search (concat "verb-0 ::= \"(shop/deploy :at \\\"main\\\"\""
                                   " \" :env \\\"\" sum-shop-environment \"\\\"\""
                                   " \" :what \\\"\" sum-shop-target \"\\\"\""
                                   " \" :replicas \\\"\" [0-9]+ \"\\\"\""
                                   " \" :note \" string \")\"\n")
                           grammar))
    (should (string-search "sum-shop-environment ::= \"staging\" | \"prod\"\n" grammar))
    ;; A string inside a value of a sum is between quotes that are escaped, in a string of Lisp.
    (should (string-search (concat "sum-shop-target ::= \"(branch\" \" \" \"\\\\\\\"\" char-nested* \"\\\\\\\"\" \")\""
                                   " | \"(commit\" \" \" \"\\\\\\\"\" ([0-9a-f]){40} \"\\\\\\\"\" \")\"\n")
                           grammar))))

(ert-deftest messo-the-types-of-two-objects-never-meet ()
  (let ((grammar (messo-grammar '((shop/deploy (:autonomy write :at "main" :asks ((env environment))
                                                :types ((environment (staging) (prod)))))
                                  (bank/pay (:autonomy write :at "main" :asks ((env environment))
                                             :types ((environment (sandbox) (live))))))
                                nil)))
    (should (string-search "sum-shop-environment ::= \"staging\" | \"prod\"\n" grammar))
    (should (string-search "sum-bank-environment ::= \"sandbox\" | \"live\"\n" grammar))))

(ert-deftest messo-the-message-the-grammar-allows-is-the-one-concione-reads ()
  ;; What the grammar lets the model write, read back, is a value of the type.
  (let ((message (car (read-from-string
                       (format "(shop/deploy :at \"main\" :env \"prod\" :what \"(commit \\\"%s\\\")\" :replicas \"3\")"
                               (make-string 40 ?a))))))
    (should (equal (car (read-from-string (plist-get (cdr message) :what)))
                   (list 'commit (make-string 40 ?a))))))

(ert-deftest messo-the-shapes-of-rx-it-knows ()
  (should (equal (messo-grammar-shape '(seq (+ digit) "." (+ digit))) "([0-9])+ \".\" ([0-9])+"))
  (should (equal (messo-grammar-shape '(** 1 3 alpha)) "([a-zA-Z]){1,3}"))
  (should (equal (messo-grammar-shape '(opt "v")) "(\"v\")?"))
  (should (equal (messo-grammar-shape '(any "a-z" ?_ (?0 . ?9))) "[a-z\\x5F0-9]"))
  (should (equal (messo-grammar-shape 'nonl) "char-nonl"))
  (should (equal (messo-grammar-shape 'nonl t) "char-nested"))
  ;; Inside a string inside a string, a quote cannot be.
  (should-not (messo-grammar-shape "a\"b" t))
  (should (equal (messo-grammar-shape "ab" t) "\"ab\""))
  ;; A quote in a literal is as it is written in a string of Lisp.
  (should (equal (messo-grammar-shape "a\"b") "\"a\\\\\\\"b\""))
  ;; What it does not know leaves the value free, and what would evaluate is never evaluated.
  (should-not (messo-grammar-shape '(eval (kill-emacs 3))))
  (should-not (messo-grammar-shape '(regexp "a.*")))
  (should-not (messo-grammar-shape '(literal x)))
  (should-not (messo-grammar-shape '(any "\"")))
  (should-not (messo-grammar-shape '(not (any "a"))))
  (should-not (messo-grammar-shape '(seq "a" (moon)))))

(ert-deftest messo-a-secret-word-is-secret-however-it-is-written ()
  ;; A word not of the form of interface 1.0 may hide a secret.
  (should-not (messo-grammar-usable-p '(shop/login (:autonomy read :at "main" :asks ((access "first written" secret))))))
  (should-not (messo-grammar-usable-p '(shop/login (:autonomy read :at "main" :asks ((access token :secret t))))))
  (should (messo-grammar-usable-p '(shop/version (:autonomy read :at "main" :asks ((env environment))))))
  ;; At which branch, the human says: without it there is no message.
  (should-not (messo-grammar-usable-p '(shop/version (:autonomy read :asks ((env environment)))))))

;;;; The model

(ert-deftest messo-the-prompt-starts-with-what-does-not-change ()
  (let* ((verbs (messo-test--verbs))
         (prompt (messo-model-prompt verbs '((ship (&key service env) "Ship.")) "the version?"
                                     '(("(shop/version :at \"main\" :env \"staging\")" . "(step x (answered \"1.0\"))")))))
    (should (string-prefix-p (concat "<|im_start|>system\n" messo-model-rules) prompt))
    (should (string-search "(shop/version :at \"main\" :env string)  ; reads, gives string\n" prompt))
    (should-not (string-search "(shop/login" prompt))
    (let ((catalog (messo-model-catalog (list messo-test--typed) nil)))
      (should (string-search "(shop/deploy :at \"main\" :env environment :what target :replicas nat :note string)  ; writes\n"
                             catalog))
      (should (string-search "shop: (environment (staging) (prod))\nshop: (target (branch (name string)) (commit (rev commit)))\n"
                             catalog)))
    (should (string-search "(ship :service string :env string)  ; a function, which may write\n" prompt))
    (should-not (string-search "Ship." prompt))
    (should-not (string-search "shop/login" prompt))
    (should (string-search "<|im_start|>user\nthe version?<|im_end|>\n" prompt))
    (should (string-search "<|im_start|>user\n<tool_response>\n(step x (answered \"1.0\"))\n</tool_response><|im_end|>\n"
                           prompt))
    (should (string-suffix-p "<|im_start|>assistant\n<think>\n\n</think>\n\n" prompt))
    (should (string-suffix-p "<|im_start|>assistant\n" (messo-model-prompt verbs nil "t" nil t)))))

(ert-deftest messo-what-the-model-wrote-is-read-and-never-evaluated ()
  (should (equal (messo-model-content "{\"content\":\"(say \\\"hi\\\")\",\"stop\":true}") '(ok "(say \"hi\")")))
  (should (eq (car (messo-model-content "<html>")) 'err))
  (should (equal (messo-model-message "<think>\nfirst I read.\n</think>\n\n(shop/version :at \"main\" :env \"x\")\n")
                 '(ok (shop/version :at "main" :env "x"))))
  (should (equal (messo-model-message "(say \"done\")") '(ok (say "done"))))
  (should (eq (car (messo-model-message "(say \"a\") (say \"b\")")) 'err))
  (should (eq (car (messo-model-message "Sure! Here is the message:")) 'err)))

(ert-deftest messo-the-request-carries-the-grammar-and-keeps-the-prompt ()
  (let ((request (json-parse-string (messo-model-request "P" "G") :object-type 'alist)))
    (should (equal (alist-get 'prompt request) "P"))
    (should (equal (alist-get 'grammar request) "G"))
    (should (eq (alist-get 'cache_prompt request) t))
    (should (equal (alist-get 'stop request) ["<|im_end|>"]))))

;;;; The turns

(ert-deftest messo-reads-and-says ()
  (pcase-let ((`(,out ,err ,code ,files)
               (messo-test--run (messo-plan (messo-test--options) "che versione ha shop in staging?")
                                '("(shop/version :at \"main\" :env \"staging\")" "(say \"In staging shop is 1.0.\")"))))
    (should (equal out (concat "(sent (shop/version :at \"main\" :env \"staging\"))\n"
                               "(step (shop/version :env \"staging\") (at \"0000000000000000000000000000000000000000\") (answered \"1.0\"))\n"
                               "(say \"In staging shop is 1.0.\")\n")))
    (should (equal err ""))
    (should (= code 0))
    ;; The second time, the model reads the answer; and the grammar was the one of the catalog.
    (should (string-search "<tool_response>\n(step (shop/version :env \"staging\") (at \"0000000000000000000000000000000000000000\") (answered \"1.0\"))\n</tool_response>"
                           (messo-test--prompt 1)))
    (should (string-search "verb-1 ::= \"(shop/version :at \\\"main\\\"\"" (alist-get 'grammar (car messo-test--requests))))
    (let ((session (messo-test--session files)))
      (should (equal (plist-get session :said) "In staging shop is 1.0."))
      (should (equal (length (plist-get session :turns)) 2)))
    ;; Done, it says its last words again, and asks nothing.
    (should (equal (seq-take (messo-test--run (messo-plan (messo-test--options) nil) nil files) 3)
                   '("(say \"In staging shop is 1.0.\")\n" "" 0)))))

(ert-deftest messo-what-would-change-waits-for-the-human ()
  (pcase-let* ((`(,out ,_ ,code ,files)
                (messo-test--run (messo-plan (messo-test--options) "build 1.0")
                                 '("(shop/build :at \"main\" :version \"1.0\")"))))
    (should (= code 3))
    (should (equal out (concat "(sent (shop/build :at \"main\" :version \"1.0\"))\n"
                               "(proposed \"(shop/build :at \\\"main\\\" :version \\\"1.0\\\")\")\n"
                               "(step (shop/build :version \"1.0\") (at \"0000000000000000000000000000000000000000\") (predicted \"shop:1.0\"))\n"
                               "(waiting \"messo --approve sends it, messo --refuse does not\")\n")))
    (should (equal (plist-get (messo-test--session files) :pending) "(shop/build :at \"main\" :version \"1.0\")"))
    ;; Asked again, without a word of the human, it still waits, and the model is not asked.
    (should (= (nth 2 (messo-test--run (messo-plan (messo-test--options) nil) nil files)) 3))
    (should (null messo-test--requests))
    ;; Approved: sent with --yes, shown as it runs, and the model reads the answer, not the build.
    (pcase-let ((`(,out ,_ ,code ,files)
                 (messo-test--run (messo-plan (messo-test--options :approve t) nil)
                                  '("(say \"Built shop:1.0.\")") files)))
      (should (= code 0))
      (should (string-prefix-p (concat "(sent (shop/build :at \"main\" :version \"1.0\"))\n"
                                       "(step (shop/build :version \"1.0\") (at \"0000000000000000000000000000000000000000\") (answered \"shop:1.0\"))\n")
                               out))
      (should (string-search "<tool_response>\n(step (shop/build :version \"1.0\") (at \"0000000000000000000000000000000000000000\") (answered \"shop:1.0\"))\n</tool_response>"
                             (messo-test--prompt 0)))
      (should-not (plist-get (messo-test--session files) :pending)))))

(ert-deftest messo-what-concione-cannot-foresee-waits-for-the-human ()
  ;; Dry, concione leaves with 3 at (unpredictable): not a failure, a message for the human.
  (pcase-let* ((`(,_ ,_ ,code ,files)
                (messo-test--run (messo-plan (messo-test--options) "build 2.0")
                                 '("(shop/build :at \"main\" :version \"2.0\")"))))
    (should (= code 3))
    (should (equal (plist-get (messo-test--session files) :pending) "(shop/build :at \"main\" :version \"2.0\")"))
    (should (string-search "(unpredictable)" (plist-get (messo-test--session files) :prediction)))))

(ert-deftest messo-what-the-human-refuses-the-model-is-told ()
  (pcase-let* ((`(,_ ,_ ,_ ,files) (messo-test--run (messo-plan (messo-test--options) "build 1.0")
                                                    '("(shop/build :at \"main\" :version \"1.0\")")))
               (`(,out ,_ ,code ,_) (messo-test--run (messo-plan (messo-test--options :refuse t) nil)
                                                     '("(say \"Not built: you did not want it.\")") files)))
    (should (= code 0))
    (should (string-prefix-p "(refused (shop/build :at \"main\" :version \"1.0\"))\n" out))
    (should (string-search "<tool_response>\n(refused)\n</tool_response>"
                           (messo-test--prompt 0)))))

(ert-deftest messo-what-fails-goes-back-to-the-model ()
  (pcase-let ((`(,out ,_ ,code ,_)
               (messo-test--run (messo-plan (messo-test--options) "version on the moon")
                                '("(shop/version :at \"main\" :env \"moon\")" "(say \"There is no moon.\")"))))
    (should (= code 0))
    (should (string-search "(failed \"(shop/version :at \\\"main\\\" :env \\\"moon\\\")\")\n" out))
    (should (string-search "<tool_response>\n(failed 1 \"no moon\")\n</tool_response>" (messo-test--prompt 1)))))

(ert-deftest messo-a-server-without-the-grammar-is-told-and-counted ()
  (pcase-let ((`(,out ,_ ,code ,files)
               (messo-test--run (messo-plan (messo-test--options) "t")
                                '("Sure! I will check the version." "(shop/nothing)" "(say \"ok\")"))))
    (should (= code 0))
    (should (string-prefix-p "(not-a-message \"Sure! I will check the version.\")\n" out))
    (should (equal (seq-map #'cdr (plist-get (messo-test--session files) :turns))
                   '("(not-a-message)" "(no-such shop/nothing)" "(said)")))))

(ert-deftest messo-the-turns-are-counted ()
  (pcase-let ((`(,out ,_ ,code ,_)
               (messo-test--run (messo-plan (messo-test--options :turns 2) "t")
                                (make-list 5 "(shop/version :at \"main\" :env \"staging\")"))))
    (should (= code 4))
    (should (string-suffix-p "(stopped \"2 messages, and no last words\")\n" out))))

(ert-deftest messo-a-model-that-does-not-answer-is-1 ()
  (should (equal (seq-take (messo-test--run (messo-plan (messo-test--options) "t") nil) 3)
                 '("" "connection refused\n[ERROR] the model does not answer at http://127.0.0.1:8080: connection refused (7)\n" 1))))

;;;; The branches

(ert-deftest messo-the-human-says-at-which-branch-each-object-is-asked ()
  ;; An object with none is not asked, and that is said; one that is not there is a wrong call.
  (pcase-let ((`(,_ ,err ,code ,files)
               (messo-test--run (messo-plan (plist-put (messo-test--options) :at nil) "t") '("(say \"ok\")"))))
    (should (equal (list err code) '("messo: no --at for shop: its verbs are not asked\n" 0)))
    (should-not (plist-get (messo-test--session files) :verbs)))
  (should (equal (seq-take (messo-test--run (messo-plan (plist-put (messo-test--options) :at '(("moon" . "main"))) "t") nil) 3)
                 '("" "messo: --at moon: not in the catalog\n" 2)))
  ;; The model does not choose another, even where the server does not keep to the grammar.
  (let ((session (list :verbs (messo-test--verbs) :functions '((ship (&key service env) "Ship.")))))
    (should (messo--sendable session '(shop/version :at "main" :env "x")))
    (should (messo--sendable session '(ship :service "shop" :env "x")))
    (dolist (message '((shop/version :at "dev" :env "x") (shop/version :env "x") (shop/version (env . "x"))
                       (shop/version :at "main" :env (kill-emacs)) (shop/version :at "main" :env)))
      (should-not (messo--sendable session message))))
  ;; From the command line: each --at counts.
  (let (seen)
    (cl-letf (((symbol-function 'messo-plan) (lambda (options _task) (setq seen (plist-get options :at)) nil)))
      (messo-script (sinopia-script-input :argv '("--at" "shop=main" "--at=bank=feat/a=b" "t"))))
    (should (equal seen '(("shop" . "main") ("bank" . "feat/a=b"))))))

;;;; Questions

(ert-deftest messo-the-model-asks-instead-of-guessing ()
  (pcase-let ((`(,out ,_ ,code ,files)
               (messo-test--run (messo-plan (messo-test--options) "restart shop")
                                '("(ask \"Which environment, staging or prod?\")"))))
    (should (= code 5))
    (should (equal out (concat "(ask \"Which environment, staging or prod?\")\n"
                               "(waiting \"messo --answer TEXT answers it\")\n")))
    ;; Without an answer it still waits; approving is not answering.
    (should (= (nth 2 (messo-test--run (messo-plan (messo-test--options) nil) nil files)) 5))
    (should (= (nth 2 (messo-test--run (messo-plan (messo-test--options :approve t) nil) nil files)) 2))
    ;; Answered: the model reads the answer, and goes on.
    (pcase-let ((`(,out ,_ ,code ,files)
                 (messo-test--run (messo-plan (messo-test--options :answer "staging") nil)
                                  '("(shop/version :at \"main\" :env \"staging\")" "(say \"1.0\")") files)))
      (should (= code 0))
      (should (string-prefix-p "(human \"staging\")\n(sent (shop/version :at \"main\" :env \"staging\"))\n" out))
      (should (string-search (concat "<|im_start|>assistant\n(ask \"Which environment, staging or prod?\")<|im_end|>\n"
                                     "<|im_start|>user\n<tool_response>\n(human \"staging\")\n</tool_response>")
                             (messo-test--prompt 0)))
      (should-not (plist-get (messo-test--session files) :question)))))

(ert-deftest messo-an-answer-without-a-question-is-2 ()
  (pcase-let ((`(,_ ,_ ,_ ,files) (messo-test--run (messo-plan (messo-test--options) "t") '("(say \"done\")"))))
    (should (= (nth 2 (messo-test--run (messo-plan (messo-test--options :answer "x") nil) nil files)) 2))))

;;;; The leash

(ert-deftest messo-the-leash-holds-every-effect ()
  (let* ((allowed (messo--allowed (messo-test--options)))
         (reached nil)
         (plan (messo-leash (list (sinopia-effect-ask '("concione" "(catalog)")
                                                      (lambda (_) (list (sinopia-effect-run '("rm" "-rf" "/")
                                                                                            (lambda (_) (setq reached t) nil))))))
                            allowed)))
    (should (equal (seq-take (sinopia-effect-denote plan (list :commands '((("concione" "(catalog)") . (ok "")))))
                             3)
                   '("" "messo: refused, it acts only through concione: run (\"rm\" \"-rf\" \"/\")\n" 1)))
    (should-not reached)
    (should-not (funcall allowed (sinopia-effect-write "/etc/passwd" "x")))
    (should-not (funcall allowed (sinopia-effect-read "/home/me/.ssh/id_ed25519" #'ignore)))
    (should-not (funcall allowed (sinopia-effect-ask '("curl" "https://elsewhere.example") #'ignore)))
    (should (funcall allowed (sinopia-effect-write "/s.eld" "x")))))

;; The effects of Sinopia are taken from its sum, not from a list written here: one that is
;; added there is asked of the leash here, on the day it is added.

(defun messo-test--what (tag word)
  "What an effect of the constructor TAG is about, for WORD: a command or a name."
  (if (memq tag '(ask run live)) (list word) word))

(defun messo-test--effect (tag word then)
  "The effect of the constructor TAG about WORD, that goes on with the plan THEN.
A write goes on with nothing: it keeps a text in WORD."
  (if (eq tag 'write)
      (sinopia-effect-write word "x")
    (list tag (messo-test--what tag word) (lambda (_) then))))

(defconst messo-test--elsewhere (list (sinopia-effect-write "/etc/passwd" "x"))
  "The plan that writes where messo may not.")

(defun messo-test--held-p (tag plan)
  "Whether PLAN, done, was refused an effect of TAG, and ended there.
Nothing was written, and nothing printed after it."
  (pcase-let ((`(,out ,err ,code ,files)
               (sinopia-effect-denote plan '(:commands ((("ok") . (ok ""))) :person ("yes")
                                             :files (("ok" . ""))))))
    (and (equal code 1)
         (equal out "")
         ;; Not at the beginning: the question of a person is said before it.
         (string-search (format "messo: refused, it acts only through concione: %s %S\n"
                                tag (messo-test--what tag "no"))
                        err)
         (equal files '(("ok" . ""))))))

(defconst messo-test--acting
  (seq-remove (lambda (tag) (memq tag '(out say exit)))
              (seq-map #'car (sinopia-card-intros sinopia-effect)))
  "The constructors of the effects that do more than say something or end the plan.")

(seq-do
 #'sinopia-law-ert
 (list
  (sinopia-law 'messo-the-leash-refuses-every-effect-it-does-not-allow
               "Whatever is not allowed is refused: every effect, but what only says or ends."
               (list (sinopia-gen-element messo-test--acting))
               (lambda (tag)
                 (messo-test--held-p
                  tag (messo-leash (list (messo-test--effect tag "no" messo-test--elsewhere)
                                         (sinopia-effect-out "after"))
                                   #'ignore))))
  (sinopia-law 'messo-the-leash-holds-what-follows-an-answer
               "What follows an effect that is allowed is held too, however deep."
               (list (sinopia-gen-list (sinopia-gen-element (remq 'write messo-test--acting)))
                     (sinopia-gen-element messo-test--acting))
               (lambda (allowed refused)
                 ;; Allowed one inside the other, and inside the last what is not.
                 (let ((plan (seq-reduce (lambda (inside tag)
                                           (list (messo-test--effect tag "ok" inside)))
                                         (reverse allowed)
                                         (list (messo-test--effect refused "no" messo-test--elsewhere)
                                               (sinopia-effect-out "after")))))
                   (messo-test--held-p
                    refused
                    (messo-leash plan (pcase-lambda (`(,tag ,what . ,_))
                                        (equal what (messo-test--what tag "ok"))))))))))

;;;; The script

(ert-deftest messo-a-wrong-call-is-2 ()
  (let ((code (lambda (&rest argv)
                (nth 2 (sinopia-effect-denote (messo-script (sinopia-script-input :argv argv)))))))
    (should (= (funcall code "--approve" "--refuse") 2))
    (should (= (funcall code "--approve" "a task") 2))
    (should (= (funcall code "--answer" "prod" "--approve") 2))
    (should (= (funcall code "--answer" "prod" "a task") 2))
    (should (= (funcall code "--turns" "0" "a task") 2))
    (should (= (funcall code "one" "two") 2))
    (should (= (funcall code "--moon") 2))
    (should (= (funcall code "--at" "shop" "a task") 2))
    (should (= (funcall code "--at" "shop=main" "--approve") 2))
    ;; Without a task and without a session there is nothing to go on with.
    (should (= (funcall code "--session" "/nowhere.eld") 2))))

;;; messo-test.el ends here
