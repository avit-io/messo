;;; messo-grammar.el --- The grammar a model writes its messages in  -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "30.1"))

;;; Commentary:
;; A model that speaks to concione writes one message a turn, and only one that concione
;; answers: (OBJECT/VERB (WORD . "VALUE")...) with the words the verb asks, a composition with
;; its words, or (say "TEXT") to the human.  The grammar says just those, in GBNF, the grammars
;; of llama.cpp: the sampler gives no other token, so what the model writes is a message,
;; whatever it would have liked to write.
;;
;; A verb is (NAME INTERFACE), as (verbs OBJECT) says it; a composition is (NAME ARGS DOC), as
;; (catalog) says it.  The words come in the order they are asked.  A verb may be asked `at' a
;; branch or a commit, first.  What a model cannot send is not in the grammar: a verb that
;; concione does not speak to, and a verb with a secret word, since a model has no secrets.

;;; Code:

(require 'seq)
(require 'subr-x)

(defun messo-grammar-usable-p (verb)
  "Whether a model can send VERB, (NAME INTERFACE).
It is one that concione speaks to, and it has no secret word."
  (pcase verb
    (`(,(pred symbolp) ,(and interface (pred plistp)))
     (and (memq (plist-get interface :autonomy) '(read write))
          (not (seq-find (lambda (word) (eq (nth 2 word) 'secret)) (plist-get interface :asks)))))))

(defun messo-grammar-args (args)
  "The words of a composition of ARGS: (REQUIRED OPTIONAL), or nil if it has none.
A composition with &rest, &body or &key has words without names, and none."
  (unless (seq-intersection args '(&rest &body &key))
    (list (seq-take-while (lambda (arg) (not (eq arg '&optional))) args)
          (cdr (memq '&optional args)))))

(defun messo-grammar--literal (text)
  "TEXT as a literal of GBNF."
  (concat "\"" (replace-regexp-in-string "[\"\\\\]" "\\\\\\&" text) "\""))

(defun messo-grammar--word (word)
  "The part of a rule that is the pair of WORD: a space, then (WORD . \"VALUE\")."
  (concat (messo-grammar--literal (format " (%s . " word)) " string \")\""))

(defun messo-grammar--rule (name head required optional)
  "The rule NAME of a message with HEAD, its REQUIRED and its OPTIONAL words.
HEAD is a literal, already of GBNF."
  (string-join (append (list name "::=" head)
                       (seq-map #'messo-grammar--word required)
                       (seq-map (lambda (word) (concat "(" (messo-grammar--word word) ")?")) optional)
                       (list "\")\""))
               " "))

(defconst messo-grammar--common
  (string-join
   '("say ::= \"(say \" string \")\""
     "at ::= \" (at . \" string \")\""
     "string ::= \"\\\"\" char* \"\\\"\""
     "char ::= [^\"\\\\\\x7F\\x00-\\x1F] | \"\\\\\" [\"\\\\nt]"
     "think ::= \"<think>\" [^<]* \"</think>\" [ \\n]*")
   "\n")
  "The rules every grammar has: the words to the human, `at', a string, a thought.")

(defun messo-grammar (verbs compositions &optional think)
  "The grammar of the messages to VERBS and COMPOSITIONS, in GBNF.
VERBS are (NAME INTERFACE), COMPOSITIONS (NAME ARGS DOC).  With THINK, a
thought between <think> and </think> comes before the message."
  (let* ((verbs (seq-filter #'messo-grammar-usable-p verbs))
         (compositions (seq-filter (lambda (composition) (messo-grammar-args (nth 1 composition)))
                                   compositions))
         (verb-rules
          (seq-map-indexed
           (pcase-lambda (`(,name ,interface) index)
             (messo-grammar--rule (format "verb-%d" index)
                                  (concat (messo-grammar--literal (format "(%s" name)) " at?")
                                  (seq-map #'car (plist-get interface :asks))
                                  nil))
           verbs))
         (composition-rules
          (seq-map-indexed
           (pcase-lambda (`(,name ,args . ,_) index)
             (pcase-let ((`(,required ,optional) (messo-grammar-args args)))
               (messo-grammar--rule (format "composition-%d" index)
                                    (messo-grammar--literal (format "(%s" name))
                                    required optional)))
           compositions))
         (alternatives (append '("say")
                               (seq-map-indexed (lambda (_ index) (format "verb-%d" index)) verbs)
                               (seq-map-indexed (lambda (_ index) (format "composition-%d" index))
                                                compositions))))
    (string-join (append (list (if think "root ::= think message" "root ::= message")
                               (concat "message ::= " (string-join alternatives " | ")))
                         verb-rules composition-rules
                         (list messo-grammar--common))
                 "\n")))

(provide 'messo-grammar)
;;; messo-grammar.el ends here
