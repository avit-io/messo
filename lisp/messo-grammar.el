;;; messo-grammar.el --- The grammar a model writes its messages in  -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "30.1"))

;;; Commentary:
;; A model that speaks to concione writes one message a turn, and only one that concione
;; answers: (OBJECT/VERB :at "BRANCH" :WORD "VALUE"...) with the words it asks, a composition with
;; its words, or (say "TEXT") to the human.  The grammar says just those, in GBNF, the grammars
;; of llama.cpp: the sampler gives no other token, so what the model writes is a message,
;; whatever it would have liked to write.
;;
;; A verb is (NAME INTERFACE), as (verbs OBJECT) says it; a composition is (NAME ARGS DOC), as
;; (catalog) says it.  The words come in the order they are asked.  A verb is asked at the
;; branch that the human said for its object, which is in its INTERFACE as :at: the grammar has
;; that branch, and no other.  What a model cannot send is not in the grammar: a verb that
;; concione does not speak to, and a verb with a secret word, since a model has no secrets.
;;
;; A word of a verb has a type (`concione-type', in the protocol of the verbs of concione), and
;; the description of the verb carries the declarations of the types it uses, in :types.  The
;; grammar keeps each value to its type: a value of a sum is one of its constructors, written
;; as Lisp inside the string of the message; a nat is digits; a string with a form keeps it,
;; when the grammar knows the forms of `rx' it is written in, and is free otherwise, and then
;; the verb refuses it.  A form is never evaluated: it comes from a description, and `rx' has
;; forms that would.  The grammar may be narrower than a type, never wider: `alpha' is the
;; letters of ASCII, and a string inside a value of a sum has no quotes or backslashes.  The
;; types are of an object, and the rules of two objects never meet.

;;; Code:

(require 'seq)
(require 'subr-x)

(defun messo-grammar-word (word)
  "WORD of the :asks of a verb as (NAME TYPE . PROPERTIES), PROPERTIES a plist.
Interface 1.0 writes it so, (NAME TYPE :doc TEXT), with :secret t if it is."
  (pcase word
    (`(,name ,(and type (pred symbolp)) . ,(and more (pred plistp))) `(,name ,type ,@more))
    (`(,name . ,_) (list name 'string))
    (_ (list word 'string))))

(defun messo-grammar-word-property (word property)
  "PROPERTY of WORD of the :asks of a verb."
  (plist-get (cddr (messo-grammar-word word)) property))

(defun messo-grammar-usable-p (verb)
  "Whether a model can send VERB, (NAME INTERFACE).
It is one that concione speaks to, at a branch that the human said; its words
are (NAME TYPE . PLIST), and none is secret.  A word of another form may
hide a secret: not usable."
  (pcase verb
    (`(,(pred symbolp) ,(and interface (pred plistp)))
     (and (memq (plist-get interface :autonomy) '(read write))
          (stringp (plist-get interface :at))
          (proper-list-p (plist-get interface :asks))
          (seq-every-p (lambda (word) (pcase word (`(,(pred symbolp) ,(pred symbolp) . ,(pred plistp)) t)))
                       (plist-get interface :asks))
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

(defun messo-grammar--shapes (shapes &optional nested)
  "SHAPES one after the other, in GBNF, or nil if one is not known.
NESTED as for `messo-grammar-shape'."
  (let ((parts (seq-map (lambda (shape) (messo-grammar-shape shape nested)) shapes)))
    (cond ((memq nil parts) nil)
          ((null parts) "\"\"")
          (t (string-join parts " ")))))

(defun messo-grammar--times (shapes suffix &optional nested)
  "SHAPES in a group of GBNF, followed by SUFFIX; or nil.
NESTED as for `messo-grammar-shape'."
  (let ((inside (messo-grammar--shapes shapes nested)))
    (and inside (concat "(" inside ")" suffix))))

(defun messo-grammar-shape (shape &optional nested)
  "SHAPE, a form of `rx', as a part of a rule of GBNF.
It matches the text of a string as it is written inside the quotes of Lisp; if
NESTED, of a string inside a string, which has no quotes or backslashes.  The
result is nil if SHAPE has a form the grammar does not know: the value is then
free.  SHAPE is read, never evaluated."
  (pcase shape
    ((pred stringp)
     (cond ((string-empty-p shape) "\"\"")
           ((not nested) (messo-grammar--literal (messo-grammar--escaped shape)))
           ((string-match-p "[\"\\[:cntrl:]]" shape) nil)
           (t (messo-grammar--literal shape))))
    ((pred characterp) (messo-grammar-shape (string shape) nested))
    ((or 'bos 'eos 'bot 'eot 'string-start 'string-end 'buffer-start 'buffer-end) "\"\"")
    ((or 'nonl 'not-newline) (if nested "char-nested" "char-nonl"))
    ((or 'anychar 'anything) (if nested "char-nested" "char"))
    ((pred symbolp)
     (let ((class (alist-get shape messo-grammar--classes))) (and class (concat "[" class "]"))))
    (`(,(or 'seq ': 'sequence 'and 'group 'submatch) . ,shapes) (messo-grammar--shapes shapes nested))
    (`(,(or 'or '|) . ,shapes)
     (let ((parts (seq-map (lambda (shape) (messo-grammar-shape shape nested)) shapes)))
       (and parts (not (memq nil parts)) (concat "(" (string-join parts " | ") ")"))))
    (`(,(or 'any 'in 'char) . ,items)
     (let ((inside (messo-grammar--class-items items)))
       (and inside (not (string-empty-p inside)) (concat "[" inside "]"))))
    (`(,(or '\? 'opt 'optional 'zero-or-one '\??) . ,shapes) (messo-grammar--times shapes "?" nested))
    (`(,(or '* 'zero-or-more '0+ '*?) . ,shapes) (messo-grammar--times shapes "*" nested))
    (`(,(or '+ 'one-or-more '1+ '+?) . ,shapes) (messo-grammar--times shapes "+" nested))
    (`(= ,(and n (pred natnump)) . ,shapes) (messo-grammar--times shapes (format "{%d}" n) nested))
    (`(>= ,(and n (pred natnump)) . ,shapes) (messo-grammar--times shapes (format "{%d,}" n) nested))
    (`(,(or '** 'repeat) ,(and n (pred natnump)) ,(and m (pred natnump)) . ,shapes)
     (and (<= n m) (messo-grammar--times shapes (format "{%d,%d}" n m) nested)))
    (`(repeat ,(and n (pred natnump)) . ,shapes) (messo-grammar--times shapes (format "{%d}" n) nested))))

;;;; Types

(defun messo-grammar--rule-name (object type)
  "The name of the rule of the sum TYPE of OBJECT, as GBNF wants it."
  (downcase (replace-regexp-in-string "[^A-Za-z0-9]+" "-" (format "sum-%s-%s" object type))))

(defun messo-grammar--fields (constructor)
  "The fields of CONSTRUCTOR, (TAG FIELD ...), each as (NAME TYPE)."
  (seq-map (lambda (field) (if (consp field) field (list field 'string))) (cdr constructor)))

(defun messo-grammar--sum-p (declaration)
  "Whether DECLARATION is of a sum: its constructors are lists."
  (and (consp declaration) (consp (cdr declaration)) (consp (cadr declaration))))

(defun messo-grammar--value (object types type &optional nested)
  "The part of a rule of GBNF for a value of TYPE of OBJECT.
TYPES are the declarations of OBJECT.  Without NESTED it is the text inside
the quotes of the message; with it, a value of Lisp inside a value of a sum."
  (let ((declaration (assq type types)))
    (cond ((eq type 'nat) "[0-9]+")
          ((messo-grammar--sum-p declaration) (messo-grammar--rule-name object type))
          (t
           (let* ((form (and (eq (nth 1 declaration) :string) (nth 2 declaration)))
                  (inside (or (and form (messo-grammar-shape form nested))
                              (if nested "char-nested*" "char*"))))
             (if nested (concat "\"\\\\\\\"\" " inside " \"\\\\\\\"\"") inside))))))

(defun messo-grammar--sum-rule (object types declaration)
  "The rule of GBNF of the sum DECLARATION of OBJECT, with the declarations TYPES."
  (concat (messo-grammar--rule-name object (car declaration)) " ::= "
          (mapconcat (lambda (constructor)
                       (if (null (cdr constructor))
                           (messo-grammar--literal (symbol-name (car constructor)))
                         (concat "\"(" (messo-grammar--escaped (symbol-name (car constructor))) "\""
                                 (mapconcat (lambda (field)
                                              (concat " \" \" " (messo-grammar--value object types (cadr field) t)))
                                            (messo-grammar--fields constructor) "")
                                 " \")\"")))
                     (cdr declaration) " | ")))

(defun messo-grammar--object (verb)
  "The object of VERB, (NAME INTERFACE): what comes before / in NAME."
  (car (split-string (symbol-name (car verb)) "/")))

(defun messo-grammar--word (word &optional object types)
  "The part of a rule that is WORD and its value: a space, then :WORD \"VALUE\".
WORD is a name, a string; or a word of the :asks of a verb of OBJECT, whose
value is of its type, with the declarations TYPES."
  (let* ((word (if (consp word) (messo-grammar-word word) (list word 'string)))
         (type (nth 1 word)))
    (if (eq type 'string)
        (concat (messo-grammar--literal (format " :%s " (car word))) " string")
      (concat (messo-grammar--literal (format " :%s \"" (car word))) " "
              (messo-grammar--value object types type)
              " " (messo-grammar--literal "\"")))))

(defun messo-grammar--rule (name head required optional &optional object types)
  "The rule NAME of a message with HEAD, its REQUIRED and its OPTIONAL words.
HEAD is a literal, already of GBNF.  The words are of OBJECT, whose types are
the declarations TYPES."
  (string-join (append (list name "::=" head)
                       (seq-map (lambda (word) (messo-grammar--word word object types)) required)
                       (seq-map (lambda (word) (concat "(" (messo-grammar--word word object types) ")?")) optional)
                       (list "\")\""))
               " "))

(defconst messo-grammar--common
  (string-join
   '("say ::= \"(say \" string \")\""
     "ask ::= \"(ask \" string \")\""
     "string ::= \"\\\"\" char* \"\\\"\""
     "char ::= [^\"\\\\\\x7F\\x00-\\x1F] | \"\\\\\" [\"\\\\nt]"
     "char-nonl ::= [^\"\\\\\\x7F\\x00-\\x1F] | \"\\\\\" [\"\\\\t]"
     "char-nested ::= [^\"\\\\\\x7F\\x00-\\x1F]"
     "think ::= \"<think>\" [^<]* \"</think>\" [ \\n]*")
   "\n")
  "The rules every grammar has: the words to the human, a string, a thought.")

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
                                  (messo-grammar--literal (format "(%s :at %S" name (plist-get interface :at)))
                                  (plist-get interface :asks)
                                  nil
                                  (messo-grammar--object (list name)) (plist-get interface :types)))
           verbs))
         ;; Each sum of each object, once: the rules of the verbs refer to them by name.
         (sum-rules
          (let ((seen nil) (rules nil))
            (dolist (verb verbs)
              (let ((object (messo-grammar--object verb))
                    (types (plist-get (nth 1 verb) :types)))
                (dolist (declaration types)
                  (let ((rule (messo-grammar--rule-name object (car declaration))))
                    (when (and (messo-grammar--sum-p declaration) (not (member rule seen)))
                      (push rule seen)
                      (push (messo-grammar--sum-rule object types declaration) rules))))))
            (reverse rules)))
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
                         verb-rules sum-rules composition-rules
                         (list messo-grammar--common))
                 "\n")))

(provide 'messo-grammar)
;;; messo-grammar.el ends here
