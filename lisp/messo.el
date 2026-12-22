;;; messo.el --- A local model that acts on the world only through concione  -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1") (sinopia "0.1.0"))
;; Keywords: tools, processes
;; URL: https://github.com/avit-io/messo

;;; Commentary:
;; The messenger.  A model served by llama-server is given a task, and it can do one thing:
;; write messages to concione.  It is held to that three times.
;;
;; - The grammar: what it writes is sampled in the grammar of the messages (`messo-grammar'),
;;   made from what concione says there is, (catalog) and (verbs OBJECT :at BRANCH), at the branch
;;   that the human says for each object, with --at.  An object without one is not asked.  It cannot write
;;   anything else, not even a message to a verb that is not there.
;; - The leash: the plan of messo runs two commands, concione and the curl that asks the
;;   model, and reads and writes one file, the session (`messo-leash').  Any other effect is
;;   refused, whatever builds it.
;; - The human: each message is first sent dry.  What only reads is answered there, and the
;;   answer goes back to the model.  What would change something is not sent: messo says it,
;;   with the prediction of concione, and leaves with 3.  Only the human sends it, with
;;   --approve, which is --yes for concione; or refuses it, with --refuse.  The model never
;;   has --yes.
;;
;; The model may also ask: (ask "QUESTION") stops it, and messo leaves with 5 until the human
;; answers with --answer; the answer goes back to the model as (human "ANSWER").  A model
;; that asks does not guess.
;;
;; The session is a file of Lisp, written after every turn: the task, the catalog, the turns,
;; and the message or the question that waits for the human.  Without a task messo goes on
;; from it.
;;
;; Exit codes: 0 the model said its last words, 1 something failed, 2 the call is wrong, 3 a
;; message waits for the human, 4 the turns are over, 5 a question waits for the human.
;;
;; In Emacs, M-x messo does the same in the buffer *messo*, and asks with `y-or-n-p' and
;; `read-string'.
;; ponytail: it is synchronous, and Emacs waits for the model.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'sinopia-sum)
(require 'sinopia-codec)
(require 'sinopia-effect)
(require 'messo-grammar)
(require 'messo-model)

(defgroup messo nil
  "A local model that acts on the world only through concione."
  :group 'tools)

(defcustom messo-server "http://127.0.0.1:8080"
  "Where llama-server is."
  :type 'string)

(defcustom messo-concione "concione"
  "The command of concione: the one that knows the objects and functions."
  :type 'string)

(defcustom messo-session-file (locate-user-emacs-file "messo.eld")
  "The file of the session of M-x messo."
  :type 'file)

(defcustom messo-turns 12
  "How many messages the model may write in a call."
  :type 'natnum)

(defcustom messo-at nil
  "The branch at which each object is asked: an alist from its name to a branch.
The verbs of an object that is not here are not asked, nor given to the model."
  :type '(alist :key-type string :value-type string))

(defcustom messo-think nil
  "Whether the model thinks before each message: better, and slower."
  :type 'boolean)

(defconst messo--kept-turns 16
  "How many of the last turns the model sees: the older ones are left out.")

(defconst messo--answer-limit 4000
  "How long an answer of concione the model is given, in characters.")

;;;; Saying, and leaving

(defun messo--fail (text &optional code)
  "The plan that says TEXT on stderr and leaves with CODE, or with 1."
  (list (sinopia-effect-say (concat text "\n")) (sinopia-effect-exit (or code 1))))

(defun messo--line (value)
  "The plan that prints VALUE as a line of Lisp."
  (list (sinopia-effect-out (format "%S\n" value))))

;;;; The leash

(defun messo--argv (command)
  "The arguments of COMMAND: a list, (input SECRET ARGV) or (told STREAMS COMMAND)."
  (pcase command (`(input ,_ ,argv) argv) (`(told ,_ ,inner) (messo--argv inner)) (_ command)))

(defun messo-leash (plan allowed)
  "PLAN, where each effect that ALLOWED refuses is not done.
ALLOWED takes an effect and says whether it may be done.  It is asked of every
effect but those that only say something or end the plan: also of one that
was not there when this was written.  One that may not be done is said, and
the plan leaves there with 1.  The plans that the effects go on with are held
in the same way."
  ;; `cond', not `pcase', so that `next' is a tail call: see `sinopia-effect--fold'.
  (named-let next ((rest plan) (done nil))
    (let* ((effect (car rest))
           (tag (car-safe effect))
           (what (car-safe (cdr-safe effect)))
           (k (car-safe (cdr-safe (cdr-safe effect)))))
      (cond ((null rest) (reverse done))
            ((and (not (memq tag '(out say exit))) (not (funcall allowed effect)))
             (append (reverse done)
                     (messo--fail (format "messo: refused, it acts only through concione: %s %S"
                                          tag (if (eq tag 'write) what (messo--argv what))))))
            ;; An effect that goes on is (TAG WHAT K): what K makes of the answer is held.
            ((functionp k)
             (next (cdr rest)
                   (cons (list tag what (lambda (result) (messo-leash (funcall k result) allowed)))
                         done)))
            (t (next (cdr rest) (cons effect done)))))))

(defun messo--curl (options)
  "The command that asks the model of OPTIONS, the request on its input."
  (list "curl" "-sS" "--fail-with-body" "--max-time" "900"
        "-H" "Content-Type: application/json" "--data-binary" "@-"
        (concat (string-remove-suffix "/" (plist-get options :server)) "/completion")))

(defun messo--allowed (options)
  "What messo of OPTIONS may do: see `messo-leash'."
  (lambda (effect)
    (pcase effect
      (`(,(or 'ask 'run 'live) ,command ,_)
       (let ((argv (messo--argv command)))
         (or (equal (car argv) (plist-get options :concione))
             (equal argv (messo--curl options)))))
      (`(read ,path ,_) (member path (list (plist-get options :session) sinopia-effect-stdin)))
      (`(write ,path ,_) (equal path (plist-get options :session)))
      (_ nil))))

;;;; Concione

(defun messo--concione (options how args k)
  "The plan that asks concione of OPTIONS with ARGS, then K of its result.
HOW is `ask' for what only reads, `run' for what changes: either way the story
of concione is shown as it comes, and its output, the values, is K's."
  (let ((argv (cons (plist-get options :concione) args)))
    (list (if (eq how 'run) (sinopia-effect-run argv k) (sinopia-effect-ask argv k)))))

(defun messo--read-lines (text)
  "The values of TEXT, one a line, as concione prints them.
Lines that do not read are left out."
  (seq-keep (lambda (line)
              (pcase (sinopia-try (lambda () (read-from-string line)))
                (`(ok (,value . ,_)) value)))
            (split-string text "\n" t)))

(defun messo--verbs (options objects k)
  "The plan that asks concione of OPTIONS the verbs of OBJECTS, then K of them.
An object is asked at its branch in :at of OPTIONS, and each of its verbs keeps
it as :at.  One that has none is not asked, and that is said."
  (named-let each ((objects objects) (verbs nil))
    (let* ((object (car objects))
           (branch (cdr (assoc (symbol-name object) (plist-get options :at)))))
      (cond
       ((null objects) (funcall k verbs))
       ((null branch)
        (cons (sinopia-effect-say (format "messo: no --at for %s: its verbs are not asked\n" object))
              (each (cdr objects) verbs)))
       (t
        (messo--concione
         options 'ask (list (format "(verbs %s :at %S)" object branch))
         (lambda (result)
           (pcase result
             (`(ok ,text)
              (each (cdr objects)
                    (append verbs
                            (seq-keep (lambda (value)
                                        (pcase value
                                          (`(verb ,name ,(and interface (pred plistp)))
                                           (list name (plist-put interface :at branch)))))
                                      (messo--read-lines text)))))
             (_ (messo--fail (format "[ERROR] concione does not say the verbs of %s: %s"
                                     object (messo--why result))))))))))))

(defun messo--catalog (options k)
  "The plan that asks concione of OPTIONS what there is.
Then K of the verbs and the functions: see `messo--verbs'."
  (messo--concione
   options 'ask '("(catalog)")
   (lambda (result)
     (pcase result
       (`(ok ,text)
        (let* ((values (messo--read-lines text))
               (objects (seq-keep (lambda (value) (pcase value (`(object ,name ,_) name))) values))
               (functions (seq-keep (lambda (value) (pcase value (`(cl-defun . ,function) function)))
                                       values))
               (unknown (seq-find (lambda (object) (not (memq (intern object) objects)))
                                  (seq-map #'car (plist-get options :at)))))
          (if unknown
              (messo--fail (format "messo: --at %s: not in the catalog" unknown) 2)
            (messo--verbs options objects (lambda (verbs) (funcall k verbs functions))))))
       (_ (messo--fail (format "[ERROR] concione does not say what there is: %s" (messo--why result))))))))

(defun messo--why (result)
  "Why RESULT, of a command, is not ok, on one line."
  (pcase result
    (`(err (exit ,code ,out ,error))
     (format "%s (%s)" (string-join (split-string (concat out "\n" error) "\n" t) " ") code))
    (`(err ,reason) (format "%S" reason))
    (_ (format "%S" result))))

;;;; The turns

(defun messo--answer (text)
  "What the model is given of TEXT, what concione printed: its lines of Lisp.
What a verb prints as it runs is not for the model."
  (let ((answer (string-join (seq-filter (lambda (line) (string-prefix-p "(" line))
                                         (split-string text "\n" t))
                             "\n")))
    (cond ((string-empty-p answer) "(nothing)")
          ((> (length answer) messo--answer-limit)
           (concat (substring answer 0 messo--answer-limit) "\n(cut)"))
          (t answer))))

(defun messo--failed (result)
  "What the model is given of RESULT, of concione, that is not ok."
  (pcase result
    (`(err (exit ,code ,out ,error))
     (let ((before (messo--answer out)))
       (concat (if (equal before "(nothing)") "" (concat before "\n"))
               (format "%S" (list 'failed code (string-trim error))))))
    (_ (format "%S" (list 'failed 1 (messo--why result))))))

(defun messo--changes-p (text)
  "Whether TEXT, what concione printed dry, says that something would change.
Dry, concione says (predicted VALUE) for a verb that writes, and leaves with 3
at (unpredictable), where it cannot see further."
  (seq-some (lambda (line) (and (string-prefix-p "(step " line)
                                (or (string-search "(predicted " line)
                                    (string-search "(unpredictable)" line))))
            (split-string text "\n" t)))

(defun messo--sendable (session message)
  "Whether MESSAGE is one the model of SESSION may send: `say', `send', or nil."
  (pcase message
    (`(say ,(pred stringp)) 'say)
    (`(ask ,(pred stringp)) 'ask)
    (`(,(and head (pred symbolp)) . ,(and words (pred proper-list-p)))
     (let ((verb (seq-find (lambda (verb) (and (eq (car verb) head) (messo-grammar-usable-p verb)))
                           (plist-get session :verbs))))
       (and (seq-every-p (pcase-lambda (`(,word ,value)) (and (keywordp word) (stringp value)))
                         (seq-split words 2))
            (if verb (equal (plist-get words :at) (plist-get (nth 1 verb) :at))
              (assq head (plist-get session :functions)))
            'send)))))

(defun messo--with-turn (session text answer)
  "SESSION, with the turn of TEXT and ANSWER at the end."
  (plist-put (copy-sequence session) :turns (append (plist-get session :turns) (list (cons text answer)))))

(defun messo--save (options session rest)
  "The plan that writes SESSION to the file of OPTIONS, then REST."
  (cons (sinopia-effect-write (plist-get options :session)
                              (concat ";; -*- mode: lisp-data -*-\n" (pp-to-string session)))
        rest))

(defun messo--wait (options session)
  "The plan that says the message of SESSION that waits for the human.
It leaves with 3."
  (messo--save
   options session
   (append (messo--line (list 'proposed (plist-get session :pending)))
           (list (sinopia-effect-out (plist-get session :prediction)))
           (messo--line '(waiting "messo --approve sends it, messo --refuse does not"))
           (list (sinopia-effect-exit 3)))))

(defun messo--asked (options session)
  "The plan that says the question of SESSION that waits for the human.
It leaves with 5."
  (messo--save
   options session
   (append (messo--line (list 'ask (plist-get session :question)))
           (messo--line '(waiting "messo --answer TEXT answers it"))
           (list (sinopia-effect-exit 5)))))

(defun messo--ask-model (options session k)
  "The plan that asks the model of OPTIONS its next message in SESSION.
Then K of the result."
  (let* ((think (plist-get options :think))
         (turns (last (plist-get session :turns) messo--kept-turns))
         (prompt (messo-model-prompt (plist-get session :verbs) (plist-get session :functions)
                                     (plist-get session :task) turns think))
         (grammar (messo-grammar (plist-get session :verbs) (plist-get session :functions) think)))
    (list (sinopia-effect-ask
           (sinopia-effect-input
            ;; Not a secret: the request goes on the standard input of curl, where it may be long.
            (sinopia-secret "request" (messo-model-request prompt grammar think))
            (messo--curl options))
           (lambda (result)
             (pcase result
               (`(ok ,json) (funcall k (messo-model-content json)))
               (_ (messo--fail (format "[ERROR] the model does not answer at %s: %s"
                                       (plist-get options :server) (messo--why result))))))))))

(defun messo--go (options session turns)
  "The plan of the next turns of SESSION, of OPTIONS.
TURNS messages are already written in this call."
  (if (>= turns (plist-get options :turns))
      (messo--save options session
                   (append (messo--line (list 'stopped (format "%d messages, and no last words" turns)))
                           (list (sinopia-effect-exit 4))))
    (messo--ask-model
     options session
     (lambda (content)
       (pcase (pcase content (`(ok ,text) (messo-model-message text)) (_ content))
         (`(err ,reason)
          ;; Only a server that does not keep to the grammar gives this: the model is told.
          (let* ((text (pcase reason (`(not-a-message ,text) text) (_ (format "%S" reason))))
                 (session (messo--with-turn session text (format "%S" '(not-a-message)))))
            (append (messo--line (list 'not-a-message text))
                    (messo--save options session (messo--go options session (1+ turns))))))
         (`(ok ,message)
          (let ((text (format "%S" message)))
            (pcase (messo--sendable session message)
              ('say
               (let ((session (plist-put (messo--with-turn session text "(said)") :said (cadr message))))
                 (messo--save options session
                              (append (messo--line message) (list (sinopia-effect-exit 0))))))
              ('ask
               (let ((session (plist-put (copy-sequence session) :question (cadr message))))
                 (messo--asked options session)))
              ('send
               (cons (sinopia-effect-out (format "%S\n" (list 'sent message)))
                     (messo--concione
                      options 'ask (list "--dry-run" text)
                      (lambda (result)
                        (pcase result
                          ;; 3: dry, it would change something and cannot see further.
                          ((or (and `(ok ,out) (guard (messo--changes-p out)))
                               `(err (exit 3 ,out ,_)))
                           (messo--wait options (plist-put (plist-put (copy-sequence session) :pending text)
                                                          :prediction out)))
                          (`(ok ,out)
                           (let ((session (messo--with-turn session text (messo--answer out))))
                             (cons (sinopia-effect-out out)
                                   (messo--save options session (messo--go options session (1+ turns))))))
                          (`(err (exit . ,_))
                           (let ((session (messo--with-turn session text (messo--failed result))))
                             (append (messo--line (list 'failed text))
                                     (messo--save options session (messo--go options session (1+ turns))))))
                          (_ (messo--fail (format "[ERROR] concione does not start: %s" (messo--why result)))))))))
              (_
               (let ((session (messo--with-turn session text (format "%S" (list 'no-such (car message))))))
                 (messo--save options session (messo--go options session (1+ turns)))))))))))))

(defun messo--resume (options session)
  "The plan that goes on with SESSION, of OPTIONS."
  (let ((pending (plist-get session :pending))
        (question (plist-get session :question))
        (answer (plist-get options :answer))
        (clear (lambda (session) (seq-reduce (lambda (session key) (plist-put session key nil))
                                             '(:pending :prediction :question) (copy-sequence session)))))
    (cond ((and question answer)
           (let ((session (messo--with-turn (funcall clear session) (format "%S" (list 'ask question))
                                            (format "%S" (list 'human answer)))))
             (append (messo--line (list 'human answer))
                     (messo--save options session (messo--go options session 0)))))
          ((and question (or (plist-get options :approve) (plist-get options :refuse)))
           (messo--fail "messo: a question waits, not a message: messo --answer TEXT" 2))
          (question (messo--asked options session))
          (answer (messo--fail "messo: no question waits for the human" 2))
          ((and pending (plist-get options :approve))
           (append
            (messo--line (list 'sent (car (read-from-string pending))))
            (messo--concione
             options 'run (list "--yes" pending)
             (lambda (result)
               (let ((session (messo--with-turn (funcall clear session) pending
                                                (pcase result
                                                  (`(ok ,out) (messo--answer out))
                                                  (_ (messo--failed result))))))
                 (cons (sinopia-effect-out (pcase result (`(ok ,out) out) (_ "")))
                       (messo--save options session (messo--go options session 1))))))))
          ((and pending (plist-get options :refuse))
           (let ((session (messo--with-turn (funcall clear session) pending
                                            (format "%S" '(refused)))))
             (append (messo--line (list 'refused (car (read-from-string pending))))
                     (messo--save options session (messo--go options session 0)))))
          (pending (messo--wait options session))
          ((plist-get options :approve)
           (messo--fail "messo: no message waits for the human" 2))
          ((plist-get session :said)
           (messo--line (list 'say (plist-get session :said))))
          (t (messo--go options session 0)))))

(defun messo--session (text)
  "The session that TEXT holds, as a result."
  (pcase (sinopia-try (lambda () (car (read-from-string text))))
    (`(ok ,(and session (pred plistp) (guard (stringp (plist-get session :task)))))
     (sinopia-ok session))
    (_ (sinopia-err 'not-a-session))))

(defun messo-plan (options task)
  "The plan of messo with OPTIONS: TASK, or without it the session that goes on.
OPTIONS is a plist: :server, :concione, :session, :turns, :think, :approve and
:refuse, as the options of the script say, and :at, as `messo-at'."
  (messo-leash
   (if task
       (messo--catalog options
                       (lambda (verbs functions)
                         (messo--go options (list :task task :verbs verbs :functions functions :turns nil)
                                    0)))
     (list (sinopia-effect-read
            (plist-get options :session)
            (lambda (read)
              (pcase (pcase read (`(ok ,text) (messo--session text)) (_ read))
                (`(ok ,session) (messo--resume options session))
                (_ (messo--fail (format "messo: no session in %s: give it a task" (plist-get options :session))
                                2)))))))
   (messo--allowed options)))

;;;; The script

(defconst messo-options
  '((server value "where llama-server is")
    (concione value "the command of concione")
    (session value "the file of the session")
    (at values "OBJECT=BRANCH, the branch at which an object is asked; once for each object")
    (turns value "how many messages the model may write")
    (think flag "the model thinks before each message")
    (approve flag "send the message that waits")
    (refuse flag "do not send it, and tell the model")
    (answer value "answer the question that waits"))
  "The options of messo.")

(defconst messo-usage
  (concat "usage: messo [--server URL] [--concione CMD] [--session FILE] [--turns N] [--think]\n"
          "             [--at OBJECT=BRANCH]... TASK\n"
          "       messo [OPTIONS] [--approve | --refuse | --answer TEXT]     goes on with the session")
  "What is said to a call that is wrong.")

(defun messo-script (input)
  "The plan of the script messo for INPUT: see `messo-usage'."
  (pcase (sinopia-try (lambda () (sinopia-flags-parse messo-options (sinopia-script-input-argv input))))
    (`(ok (,flags ,arguments))
     (let ((turns (string-to-number (or (alist-get 'turns flags) (number-to-string messo-turns))))
           (ats (seq-keep (lambda (flag) (and (eq (car flag) 'at) (cdr flag))) flags))
           (options (list :server (or (alist-get 'server flags) messo-server)
                          :concione (or (alist-get 'concione flags) messo-concione)
                          :session (or (alist-get 'session flags) "messo.eld")
                          :think (alist-get 'think flags)
                          :approve (alist-get 'approve flags)
                          :refuse (alist-get 'refuse flags)
                          :answer (alist-get 'answer flags))))
       (cond ((< turns 1) (messo--fail messo-usage 2))
             ;; The branches are of the task: the session that goes on has its own.
             ((and ats (null arguments)) (messo--fail messo-usage 2))
             ((not (seq-every-p (lambda (at) (string-match-p "\\`[^=]+=.+\\'" at)) ats)) (messo--fail messo-usage 2))
             ((< 1 (seq-count #'identity (list (plist-get options :approve) (plist-get options :refuse)
                                                (plist-get options :answer))))
              (messo--fail messo-usage 2))
             ((and arguments (or (plist-get options :approve) (plist-get options :refuse)
                                 (plist-get options :answer)))
              (messo--fail messo-usage 2))
             ((cdr arguments) (messo--fail messo-usage 2))
             (t (messo-plan (append (list :turns turns
                                          :at (seq-map (lambda (at)
                                                         (let ((cut (string-search "=" at)))
                                                           (cons (substring at 0 cut) (substring at (1+ cut)))))
                                                       ats))
                                    options)
                            (car arguments))))))
    (_ (messo--fail messo-usage 2))))

;;;; In Emacs

(defun messo--options ()
  "The options of M-x messo, from the variables of the group `messo'."
  (list :server messo-server :concione messo-concione :session (expand-file-name messo-session-file)
        :turns messo-turns :think messo-think :at messo-at))

;;;###autoload
(defun messo (task)
  "Give TASK to the messenger, in the buffer *messo*.
With an empty TASK it goes on with the session.  A message that would change
something is shown, and sent only if you say so."
  (interactive "sMesso, che cosa? ")
  (let ((buffer (get-buffer-create "*messo*")))
    (with-current-buffer buffer (lisp-data-mode))
    (display-buffer buffer)
    (named-let go ((plan (messo-plan (messo--options) (and (not (string-empty-p task)) task))))
      (let ((code (nth 2 (sinopia-effect-perform
                          plan (lambda (_channel text)
                                 (with-current-buffer buffer
                                   (goto-char (point-max))
                                   (insert text))
                                 (redisplay))))))
        (pcase code
          (3 (go (messo-plan (plist-put (messo--options)
                                        (if (y-or-n-p "Messo: lo mando davvero? ") :approve :refuse)
                                        t)
                             nil)))
          (5 (go (messo-plan (plist-put (messo--options) :answer (read-string "Messo chiede: "))
                             nil))))))))

(provide 'messo)
;;; messo.el ends here
