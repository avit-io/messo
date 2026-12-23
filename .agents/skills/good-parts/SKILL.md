---
name: good-parts
description: The subset of Emacs Lisp that the projects of avit-io are written in - functions and values, no macros of one's own, no assignment to local names, nothing destructive. Use it every time you write or change Emacs Lisp (.el) in a repository that has this skill, before the first line and before saying it is done, and when someone asks for the good parts, or why there is a macro (le parti buone, niente macro, perché c'è una macro).
---

# The good parts

These rules are of Sinopia, and hold in every repository that has this skill. They are not a
matter of taste: do not leave them because in this case it would read better.

1. **Lexical, always.** The first line of a file has `lexical-binding: t`; of a script, the second.
2. **A local name is never assigned again.** No `setq`, `setf`, `push`, `pop`, `cl-incf`, `cl-decf`
   on a parameter or a name of `let`. A value is built: `seq-map`, `seq-reduce`, `named-let`.
   `setq` is for the global variables of Emacs.
3. **Nothing destructive.** Not `nreverse`, `nconc`, `mapcan`, `delete`, `delq`, `sort`, `setcar`,
   `setcdr`: there is one that builds, as `reverse`, `append`, `seq-mapcat`, `remove`, `remq`,
   `seq-sort`.
4. **No macros**, unless the reason is very strong. Not `defmacro`, `cl-defmacro`, `macrolet`,
   `cl-macrolet`, `pcase-defmacro`. The only one that has it is `sinopia-defdata`, of Sinopia. Those
   that Emacs has are used as they are.
5. **Nor `cl-loop`, `eval`, `defadvice`.** The first is a language of its own; the second loses the
   scope: use a function; for the third there is `advice-add`.

## Instead of a macro

Who reads must be able to say of each name where it comes from, without expanding anything.

| You want                                 | You write                                                    |
|------------------------------------------|---------------------------------------------------------------|
| to run a body with something around it   | a function that takes the body: `(with-that (lambda () ...))` |
| names that are bound in the body         | the arguments of that `lambda`                               |
| to define many things alike              | a table, and a function that reads it                        |
| a step a line, a nicer syntax            | nothing: functions, one in the other, or `let*`              |
| to describe something                    | a function that gives values, as `sinopia-law` does          |

**A small language is a macro too**, also when a function reads it: marks such as `->` or `=` in the
middle of a list, keywords that hold code, names that look like functions and are not. If it has to
be explained what is Lisp and what is not, it is wrong. Data that a function reads is fine, as long
as it is data: no code in it.

**When the reason is strong enough.** A macro has to do both:

- it saves a great many lines, in many places that are there today, not in one to come;
- who has never seen it understands it at once, without its commentary.

`sinopia-steps` wrote `use` of Gleam in place of nested `lambda`: it saved some indentation, and
its words were not Emacs Lisp. It was taken away. So a nicer syntax, or one that another language
has, is no reason.

If you think that a macro does both, still do not write it. Show the code with functions and the
code with the macro, count the lines, and ask the user. If the answer is yes, its name goes in
`sinopia-good-parts-macros`, in Sinopia, with the reason.

## Before saying it is done

The rules are checked by Sinopia's `tools/good-parts.el`:

```
emacs --batch -Q -l SINOPIA/tools/good-parts.el --eval \
  '(dolist (file (directory-files "lisp" t "\\.el\\'"))
     (seq-do (function princ) (seq-map (lambda (v) (concat v "\n")) (sinopia-good-parts-check-file file))))'
```

It prints nothing when all is well. If the tests of the repository do not run it, run it yourself on
what you wrote, and say so. What was already there and does not keep to the rules is not to be
repaired on the way: say it, and go on. The check does not see a small language: that is yours to see.

The reasons, with examples, are in Sinopia's book: `libro/06-parti-buone.org`,
<https://avit-io.github.io/sinopia/>.
