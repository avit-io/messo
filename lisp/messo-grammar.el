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
;;
;; A word of a verb may say the shape of its value, in `rx' (:shape, in the protocol of the
;; verbs of concione): the grammar keeps the value to it, so a model cannot write a value the
;; verb would refuse.  The forms of `rx' that the grammar knows are translated; a shape with
;; any other leaves the value free, and the verb refuses it if it must.  A shape is never
;; evaluated: it comes from a description, and `rx' has forms that would.  The grammar may be
;; narrower than the shape, never wider: `alpha' is the letters of ASCII.

;;; Code:

(require 'seq)
(require 'subr-x)

(defun messo-grammar-word (word)
  "WORD of the :asks of a verb as (NAME DOC . PROPERTIES), PROPERTIES a plist.
`secret' alone, as the protocol of the verbs first wrote it, is :secret t."
  (pcase word
    (`(,name ,doc secret . ,more) `(,name ,doc :secret t ,@more))
    (`(,name ,doc . ,(and more (pred plistp))) `(,name ,doc ,@more))
    (`(,name ,doc . ,_) (list name doc))
    (`(,name) (list name ""))
    (_ (list word ""))))

(defun messo-grammar-word-property (word property)
  "PROPERTY of WORD of the :asks of a verb."
  (plist-get (cddr (messo-grammar-word word)) property))

(defun messo-grammar-usable-p (verb)
  "Whether a model can send VERB, (NAME INTERFACE).
It is one that concione speaks to, and it has no secret word."
  (pcase verb
    (`(,(pred symbolp) ,(and interface (pred plistp)))
     (and (memq (plist-get interface :autonomy) '(read write))
          (proper-list-p (plist-get interface :asks))
          (not (seq-find (lambda (word) (messo-grammar-word-property word :secret))
                         (plist-get interface :asks)))))))

(defun messo-grammar-args (args)
  "The words of a composition of ARGS: (REQUIRED OPTIONAL), or nil if it has none.
A composition with &rest, &body or &key has words without names, and none."
  (unless (seq-intersection args '(&rest &body &key))
    (list (seq-take-while (lambda (arg) (not (eq arg '&optional))) args)
          (cdr (memq '&optional args)))))

(defun messo-grammar--literal (text)
  "TEXT as a literal of GBNF."
  (concat "\"" (replace-regexp-in-string "[\"\\\\]" "\\\\\\&" text) "\""))

;;;; Shapes

(defconst messo-grammar--classes
  '((digit . "0-9") (numeric . "0-9") (num . "0-9")
    (alpha . "a-zA-Z") (alphabetic . "a-zA-Z") (letter . "a-zA-Z")
    (alnum . "a-zA-Z0-9") (alphanumeric . "a-zA-Z0-9")
    (lower . "a-z") (lower-case . "a-z") (upper . "A-Z") (upper-case . "A-Z")
    (xdigit . "0-9a-fA-F") (hex-digit . "0-9a-fA-F") (hex . "0-9a-fA-F"))
  "The classes of `rx' the grammar knows, and their characters, of ASCII.")

(defun messo-grammar--escaped (text)
  "TEXT as it is inside a string of Lisp: its quotes and backslashes escaped."
  (let ((print-escape-newlines t))
    (substring (prin1-to-string text) 1 -1)))

(defun messo-grammar--char (char)
  "CHAR in a class of GBNF: itself if a letter or a digit, else escaped."
  (cond ((or (<= ?a char ?z) (<= ?A char ?Z) (<= ?0 char ?9)) (string char))
        ((< char 256) (format "\\x%02X" char))
        ((< char 65536) (format "\\u%04X" char))))

(defun messo-grammar--class-items (items)
  "The inside of a class of GBNF of ITEMS, the arguments of `any' in `rx'; or nil.
A class with a quote, a backslash or a character of control is left free:
inside a string of Lisp they are not themselves."
  (catch 'free
    (let ((bad (lambda (char) (or (memq char '(?\" ?\\)) (< char 32) (= char 127) (> char 65535)))))
      (apply #'concat
             (seq-map
              (lambda (item)
                (pcase item
                  ((pred stringp)
                   (let ((chars (string-to-list item)) (out ""))
                     (while chars
                       (let ((char (car chars)))
                         (when (funcall bad char) (throw 'free nil))
                         (if (and (cddr chars) (eq (cadr chars) ?-))
                             (let ((end (caddr chars)))
                               (when (funcall bad end) (throw 'free nil))
                               (setq out (concat out (messo-grammar--char char) "-" (messo-grammar--char end))
                                     chars (cdddr chars)))
                           (setq out (concat out (messo-grammar--char char))
                                 chars (cdr chars)))))
                     out))
                  ((pred characterp)
                   (if (funcall bad item) (throw 'free nil) (messo-grammar--char item)))
                  (`(,(and from (pred characterp)) . ,(and to (pred characterp)))
                   (if (or (funcall bad from) (funcall bad to)) (throw 'free nil)
                     (concat (messo-grammar--char from) "-" (messo-grammar--char to))))
                  ((pred symbolp)
                   (or (alist-get item messo-grammar--classes) (throw 'free nil)))
                  (_ (throw 'free nil))))
              items)))))

(defun messo-grammar--shapes (shapes)
  "SHAPES one after the other, in GBNF, or nil if one is not known."
  (let ((parts (seq-map #'messo-grammar-shape shapes)))
    (cond ((memq nil parts) nil)
          ((null parts) "\"\"")
          (t (string-join parts " ")))))

(defun messo-grammar--times (shapes suffix)
  "SHAPES in a group of GBNF, followed by SUFFIX; or nil."
  (let ((inside (messo-grammar--shapes shapes)))
    (and inside (concat "(" inside ")" suffix))))

(defun messo-grammar-shape (shape)
  "SHAPE, a form of `rx', as a part of a rule of GBNF.
It matches the text of a string.
What is matched is the value as it is written inside the quotes of Lisp.  The
result is nil if SHAPE has a form the grammar does not know: the value is then
free.  SHAPE is read, never evaluated."
  (pcase shape
    ((pred stringp) (if (string-empty-p shape) "\"\"" (messo-grammar--literal (messo-grammar--escaped shape))))
    ((pred characterp) (messo-grammar-shape (string shape)))
    ((or 'bos 'eos 'bot 'eot 'string-start 'string-end 'buffer-start 'buffer-end) "\"\"")
    ((or 'nonl 'not-newline) "char-nonl")
    ((or 'anychar 'anything) "char")
    ((pred symbolp)
     (let ((class (alist-get shape messo-grammar--classes))) (and class (concat "[" class "]"))))
    (`(,(or 'seq ': 'sequence 'and 'group 'submatch) . ,shapes) (messo-grammar--shapes shapes))
    (`(,(or 'or '|) . ,shapes)
     (let ((parts (seq-map #'messo-grammar-shape shapes)))
       (and parts (not (memq nil parts)) (concat "(" (string-join parts " | ") ")"))))
    (`(,(or 'any 'in 'char) . ,items)
     (let ((inside (messo-grammar--class-items items)))
       (and inside (not (string-empty-p inside)) (concat "[" inside "]"))))
    (`(,(or '\? 'opt 'optional 'zero-or-one '\?? ) . ,shapes) (messo-grammar--times shapes "?"))
    (`(,(or '* 'zero-or-more '0+ '*?) . ,shapes) (messo-grammar--times shapes "*"))
    (`(,(or '+ 'one-or-more '1+ '+?) . ,shapes) (messo-grammar--times shapes "+"))
    (`(= ,(and n (pred natnump)) . ,shapes) (messo-grammar--times shapes (format "{%d}" n)))
    (`(>= ,(and n (pred natnump)) . ,shapes) (messo-grammar--times shapes (format "{%d,}" n)))
    (`(,(or '** 'repeat) ,(and n (pred natnump)) ,(and m (pred natnump)) . ,shapes)
     (and (<= n m) (messo-grammar--times shapes (format "{%d,%d}" n m))))
    (`(repeat ,(and n (pred natnump)) . ,shapes) (messo-grammar--times shapes (format "{%d}" n)))))

(defun messo-grammar--word (word)
  "The part of a rule that is the pair of WORD: a space, then (WORD . \"VALUE\").
WORD is a name, or a word of the :asks of a verb, whose value keeps its shape."
  (let* ((name (if (consp word) (car word) word))
         (shape (and (consp word) (messo-grammar-word-property word :shape)))
         (value (and shape (messo-grammar-shape shape))))
    (if value
        (concat (messo-grammar--literal (format " (%s . \"" name)) " " value " " (messo-grammar--literal "\")"))
      (concat (messo-grammar--literal (format " (%s . " name)) " string \")\""))))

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
     "ask ::= \"(ask \" string \")\""
     "at ::= \" (at . \" string \")\""
     "string ::= \"\\\"\" char* \"\\\"\""
     "char ::= [^\"\\\\\\x7F\\x00-\\x1F] | \"\\\\\" [\"\\\\nt]"
     "char-nonl ::= [^\"\\\\\\x7F\\x00-\\x1F] | \"\\\\\" [\"\\\\t]"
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
                                  (plist-get interface :asks)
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
         (alternatives (append '("say" "ask")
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
