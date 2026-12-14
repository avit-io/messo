;;; messo-model.el --- What is said to the model, and what is read of its answer  -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "30.1") (sinopia "0.1.0"))

;;; Commentary:
;; The model is served by llama-server, of llama.cpp, and asked on its endpoint /completion:
;; a prompt in the form of the chat of Qwen (ChatML), and the grammar of the messages.  The
;; prompt starts with what does not change, the rules and the catalog, and then the task:
;; llama-server keeps what it has read, and a turn reads only the lines it adds.
;;
;; A turn of the transcript is (TEXT . ANSWER): the message the model wrote, and what concione
;; answered, as lines of Lisp.  The answer goes back to the model as a tool response.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'sinopia-sum)
(require 'messo-grammar)

(defconst messo-model-rules
  "You are messo, a messenger. You cannot act on the world yourself: you write messages, and \
concione delivers them to the repositories, which answer for themselves. Each turn you write \
exactly one message, a line of Lisp, and nothing else.

A message is one of:
- a verb of an object, (OBJECT/VERB (WORD . \"VALUE\")...), with the words it asks, in order;
  it may be asked at a branch or a commit first: (OBJECT/VERB (at . \"main\") (WORD . \"VALUE\")...)
- a composition, which sends several messages itself, with its words;
- (ask \"QUESTION\"), to the human, when the task leaves out something you must know, as which
  environment or which commit: never guess it. The answer comes back as (human \"ANSWER\").
- (say \"TEXT\"), to the human: it ends your work. Say what you found or did, or why you could not.
Every value is a string. A word of type string takes any text; nat takes digits; a sum is one
of its constructors, written as Lisp inside the string: (env . \"staging\"),
(what . \"(commit \\\"0123\\\")\"); a type (NAME :string FORM) is a string of that form, in rx.

Concione answers each message with lines of Lisp:
  (step MESSAGE (at COMMIT) (answered VALUE))   a verb answered, at that commit
  (done VALUE)                      a composition gave its value
  (failed CODE \"WHY\")               it failed: read why, and send a better message
  (refused)                         the human did not want it: do something else, or say why not
  (not-a-message)                   what you wrote is not one message
  (no-such HEAD)                    there is no verb or composition HEAD
A message that would change something is shown to the human before it is sent.

Read before you change. Do not send the same message twice unless something has changed."
  "What the model is told first, before the catalog.")

(defun messo-model--verb-line (verb)
  "The line that tells the model of VERB, (NAME INTERFACE)."
  (pcase-let* ((`(,name ,interface) verb)
               (asks (seq-map #'messo-grammar-word (plist-get interface :asks))))
    (concat (format "(%s%s)" name (mapconcat (lambda (word) (format " (%s . %s)" (car word) (nth 1 word))) asks ""))
            (format "  ; %s" (if (eq (plist-get interface :autonomy) 'read) "reads" "writes"))
            (let ((gives (plist-get interface :gives)))
              (if (and gives (symbolp gives)) (format ", gives %s" gives) "")))))

(defun messo-model--types (verbs)
  "The declarations of the types of VERBS, one a line, each once by object."
  (let ((seen nil) (lines nil))
    (dolist (verb verbs)
      (let ((object (messo-grammar--object verb)))
        (dolist (declaration (plist-get (nth 1 verb) :types))
          (unless (member (cons object (car declaration)) seen)
            (push (cons object (car declaration)) seen)
            (push (format "%s: %S" object declaration) lines)))))
    (reverse lines)))

(defun messo-model--composition-line (composition)
  "The line that tells the model of COMPOSITION, (NAME ARGS DOC).
Its words are strings; its documentation is for who reads its code."
  (pcase-let* ((`(,name ,args . ,_) composition)
               (`(,required ,optional) (messo-grammar-args args)))
    (concat (format "(%s%s%s)" name
                    (mapconcat (lambda (word) (format " (%s . string)" word)) required "")
                    (mapconcat (lambda (word) (format " [(%s . string)]" word)) optional ""))
            "  ; a composition, which may write")))

(defun messo-model-catalog (verbs compositions)
  "What the model is told of VERBS and COMPOSITIONS, those it can send."
  (let ((verbs (seq-filter #'messo-grammar-usable-p verbs))
        (compositions (seq-filter (lambda (composition) (messo-grammar-args (nth 1 composition)))
                                  compositions)))
    (concat "The verbs:\n"
            (if verbs (mapconcat (lambda (verb) (concat (messo-model--verb-line verb) "\n")) verbs "")
              "(none)\n")
            (let ((types (messo-model--types verbs)))
              (if types (concat "\nThe types, of each object:\n" (mapconcat (lambda (line) (concat line "\n")) types ""))
                ""))
            "\nThe compositions:\n"
            (if compositions
                (mapconcat (lambda (composition) (concat (messo-model--composition-line composition) "\n"))
                           compositions "")
              "(none)\n"))))

(defun messo-model--turn (role text)
  "TEXT as a turn of ROLE, in ChatML."
  (format "<|im_start|>%s\n%s<|im_end|>\n" role text))

(defun messo-model-prompt (verbs compositions task turns &optional think)
  "The prompt of TASK, with VERBS and COMPOSITIONS, after TURNS.
TURNS are (TEXT . ANSWER), the oldest first.  Without THINK the model is told
to answer at once, with an empty thought."
  (concat (messo-model--turn "system" (concat messo-model-rules "\n\n" (messo-model-catalog verbs compositions)))
          (messo-model--turn "user" task)
          (mapconcat (pcase-lambda (`(,text . ,answer))
                       (concat (messo-model--turn "assistant" text)
                               (messo-model--turn "user" (format "<tool_response>\n%s\n</tool_response>" answer))))
                     turns "")
          "<|im_start|>assistant\n"
          (if think "" "<think>\n\n</think>\n\n")))

(defun messo-model-request (prompt grammar &optional think)
  "The body of the request of PROMPT and GRAMMAR to /completion, as JSON.
The sampling is the one Qwen advises, with THINK or without."
  (json-serialize
   `((prompt . ,prompt)
     (grammar . ,grammar)
     (n_predict . ,(if think 2048 256))
     (temperature . ,(if think 0.6 0.7))
     (top_p . ,(if think 0.95 0.8))
     (top_k . 20)
     (cache_prompt . t)
     (stop . ["<|im_end|>"]))))

(defun messo-model-content (json)
  "What the model wrote, from JSON, the answer of /completion: a result."
  (pcase (sinopia-try (lambda () (alist-get 'content (json-parse-string json :object-type 'alist))))
    (`(ok ,(and content (pred stringp))) (sinopia-ok content))
    (_ (sinopia-err (list 'not-an-answer (string-trim json))))))

(defun messo-model-message (content)
  "The message that CONTENT holds, as a result.
A thought before it is left out; after it only blanks may follow.  It is read,
never evaluated."
  (let ((text (string-trim (if (string-match "\\`[ \t\n]*<think>\\(?:.\\|\n\\)*?</think>" content)
                               (substring content (match-end 0))
                             content))))
    (pcase (sinopia-try (lambda () (read-from-string text)))
      ((and `(ok (,message . ,end)) (guard (string-blank-p (substring text end))))
       (sinopia-ok message))
      (_ (sinopia-err (list 'not-a-message text))))))

(provide 'messo-model)
;;; messo-model.el ends here
