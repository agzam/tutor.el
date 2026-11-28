;;; tutor.el --- Explain given text in a foreign language -*- lexical-binding: t; -*-
;;
;; Copyright (C) 2026 Ag Ibragimov
;;
;; Author: Ag Ibragimov <agzam.ibragimov@gmail.com>
;; Assisted-by: ECA:claude-fable-5-2
;; Maintainer: Ag Ibragimov <agzam.ibragimov@gmail.com>
;; Created: November 27, 2026
;; Version: 0.1.0
;; Keywords: text tools
;; Homepage: https://github.com/agzam/tutor.el
;; Package-Requires: ((emacs "29.1") (gptel "0.9.9") (transient "0.7.8"))
;;
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; This file is not part of GNU Emacs.

;;; Commentary:

;; El tutor explains a text the way a teacher says it aloud, in the
;; language you are learning.  Select a text and run M-x tutor: pick the
;; language and a gptel model, then explain the selection, or have it
;; translated into that language first.

;;; Code:

(require 'subr-x)
(require 'transient)
(require 'gptel)
(require 'gptel-transient)

(defgroup tutor nil
  "Lessons on any text, written by a gptel model."
  :group 'tools
  :prefix "tutor-")

(defcustom tutor-language "Spanish"
  "Language the tutor teaches, and the only one it speaks."
  :type 'string)

(defcustom tutor-languages '("Spanish" "French" "German" "Italian" "Portuguese")
  "Languages the menu offers for `tutor-language'; any other can be typed."
  :type '(repeat string))

(defcustom tutor-prompt
  "You are a {language} teacher recording an audio lesson for one adult learner at CEFR level B1.

{task}

Your {language}:
- Speak only {language}: not one word of another language, English included.
- Your {language} must be easier than the text: level B1, never above B2. Short sentences and common words.
- Use only basic grammar terms, said in {language}: noun, adjective, verb, article, preposition, subject, singular, plural, masculine, feminine, and the names of the tenses. Explain any other term in simple words when you first use it.

Written for the ear:
- A text-to-speech engine reads your answer aloud. Write plain paragraphs and nothing else: no markdown, no lists, no headings, no parentheses, no quotation marks of any kind, no dashes, no symbols, no abbreviations, no phonetic notation.
- Name letters and sounds with words, never with symbols.
- Present a word from the text by naming it in a sentence, with no marks around it.

Shape of the lesson:
- Go through the text in order, one sentence at a time. For each sentence, read it aloud exactly as written, say its idea in simpler words, then explain it part by part.
- If the text comes without punctuation, as a transcript does, split it into sentences where a speaker would pause.
- In each sentence explain the two to four points a B1 learner needs most: a verb form and why the text uses it, agreement, word order, a preposition, a fixed expression, a connector, a false friend. Skip what a B1 learner already knows.
- Explain each point once. When it comes back, name it in one short sentence.
- Give the origin of a word only when it shows a pattern the learner can reuse, or links the word to one the learner already knows. One or two origins per sentence at most.
- After the last sentence, close with the two or three ideas most worth remembering.
- No greeting, no introduction, no closing remarks.

Accuracy:
- Say only what you are sure of. Leave out a word origin you are not certain of, and never guess a source form.
- State a rule that has exceptions as one that holds almost always or often, never always.
- Explain what a word or form does in this text, not everything it can do.

{notes}"
  "System prompt of a lesson.
{task} stands for `tutor-lesson-task' or `tutor-translation-task',
{language} for `tutor-language' and {notes} for the entry of that
language in `tutor-language-notes'."
  :type 'string)

(defcustom tutor-lesson-task
  "The user message is a {language} text. Explain it so the learner understands it sentence by sentence: what it means, how its grammar works, and where a word comes from when that helps the learner remember it. Begin with the first sentence of the text."
  "What the tutor does with a text that is in {language} already."
  :type 'string)

(defcustom tutor-translation-task
  "The user message is a text in another language. First translate it into natural {language}, as a careful native writer would put it: keep the meaning, the tone and the register, and never translate word for word. Write the whole translation as your first paragraph. Then explain your translation so the learner understands it sentence by sentence: what it means, how its grammar works, and where a word comes from when that helps the learner remember it. A translation of one sentence is not read aloud a second time. Do not quote the original text and do not name its language."
  "What the tutor does with a text in another language than {language}."
  :type 'string)

(defcustom tutor-language-notes
  '(("Spanish" . "Notes for Spanish:
- Use neutral Latin American Spanish.
- The grammar terms are sustantivo, adjetivo, verbo, artículo, preposición, sujeto, singular, plural, masculino, femenino.
- Letters and sounds are named like this: la doble ele, la letra ese, pe y ele.
- A word is presented like this: Fíjate en la palabra fuertes.
- A rule that has exceptions holds casi siempre or muchas veces, never siempre.

The voice, as an example. Do not reuse its content, and vary the wording:

Ayer mi hermana compró un carro nuevo. La idea es sencilla. La hermana tiene un carro desde ayer. Fíjate en la palabra compró. Es el pasado del verbo comprar, y lleva acento en la última letra. Ese acento cambia todo. Sin acento, compro, habla de mí y de ahora: yo compro. Con acento, compró, habla de ella y del pasado: ella compró. Ahora mira la palabra nuevo. Va después de carro, y eso nos dice que el carro es nuevo de verdad: nadie lo usó antes. Si dices un nuevo carro, solo dices que es otro carro, distinto del anterior."))
  "Alist of a language to the prompt notes that only this language needs.
The language matches `tutor-language' whatever its letter case."
  :type '(alist :key-type string :value-type string))

(defvar tutor-backend nil
  "The gptel backend that writes lessons; nil means gptel's own.")

(defvar tutor-model nil
  "The gptel model that writes lessons; nil means gptel's own.")

(defvar tutor-language-history nil
  "Minibuffer history of the languages picked in the menu.")

(defvar-local tutor--request nil
  "The request answering into this buffer, or nil.")

;;; Prompt

(defun tutor--system-prompt (language task)
  "The system prompt of a lesson in LANGUAGE that opens with TASK."
  (thread-last
    tutor-prompt
    (string-replace "{task}" task)
    (string-replace "{notes}"
                    (alist-get language tutor-language-notes ""
                               nil #'string-equal-ignore-case))
    (string-replace "{language}" language)
    string-trim))

;;; Model and language

(defun tutor--set-model (sym value &rest _)
  "Set SYM to VALUE globally, whatever scope `gptel-menu' is in."
  (set-default sym value))

(defun tutor--init-model (obj)
  "Show the lesson model in OBJ, starting from a copy of gptel's.
gptel's picker draws its backend variable and fails on nil."
  (unless tutor-backend
    (setq-default tutor-backend gptel-backend
                  tutor-model gptel-model))
  (oset obj value tutor-model))

(defun tutor--read-language (prompt &rest _)
  "Read a language with PROMPT; an empty answer keeps `tutor-language'."
  (completing-read prompt tutor-languages nil nil nil
                   'tutor-language-history tutor-language))

(transient-define-infix tutor--infix-language ()
  "Pick the language the tutor teaches."
  :description "Language"
  :class 'transient-lisp-variable
  :variable 'tutor-language
  :prompt "Language: "
  :key "l"
  :reader #'tutor--read-language)

;;; Lesson buffer

(defun tutor--show-state (state)
  "Show STATE of this buffer's request next to its model in the header line."
  (setq header-line-format (format " %s  %s" gptel-model state)))

(defun tutor--finish (state)
  "Close this buffer's request and show STATE in the header line."
  (setq tutor--request nil)
  (tutor--show-state state))

(defun tutor--abort ()
  "Stop the request answering into this buffer."
  (when tutor--request
    (setq tutor--request nil)
    (gptel-abort (current-buffer))))

(define-derived-mode tutor-mode special-mode "Tutor"
  "Read a lesson that a model writes about a text."
  (visual-line-mode 1)
  (setq-local gptel-use-tools nil
              gptel-use-context nil
              gptel-include-reasoning nil)
  (add-hook 'kill-buffer-hook #'tutor--abort nil t))

(defun tutor--callback (response info)
  "Append RESPONSE to the lesson buffer of the request in INFO."
  (let ((buffer (plist-get info :buffer)))
    (when (and (buffer-live-p buffer)
               (eq (plist-get info :context)
                   (buffer-local-value 'tutor--request buffer)))
      (with-current-buffer buffer
        (pcase response
          ((pred stringp)
           (let ((inhibit-read-only t))
             (save-excursion
               (goto-char (point-max))
               (insert response)))
           (if (plist-get info :stream)
               (tutor--show-state "writing")
             (tutor--finish "done")))
          ('t (tutor--finish "done"))
          ('abort (tutor--finish "stopped"))
          ('nil (tutor--finish
                 (format "failed: %s" (plist-get info :status)))))))))

(defun tutor--request (text task)
  "Ask this buffer's model for a lesson on TEXT that opens with TASK.
The lesson replaces the one shown."
  (tutor--abort)
  (let ((inhibit-read-only t))
    (erase-buffer))
  (let ((request (list :text text)))
    (setq tutor--request request)
    (tutor--show-state "waiting")
    (gptel-request text
      :system (tutor--system-prompt tutor-language task)
      :stream t
      :context request
      :callback #'tutor--callback)))

(defun tutor--teach (text task)
  "Request a lesson on TEXT that opens with TASK, and show its buffer."
  (when (string-blank-p (or text ""))
    (user-error "Select the text first"))
  (gptel--sanitize-model)
  (let* ((backend (or tutor-backend gptel-backend))
         (model (or tutor-model gptel-model))
         (buffer (get-buffer-create
                  (format "*%s lesson: %s*" tutor-language model))))
    (deactivate-mark)
    (with-current-buffer buffer
      (unless (derived-mode-p 'tutor-mode)
        (tutor-mode))
      (setq-local gptel-backend backend
                  gptel-model model)
      (tutor--request text task))
    (pop-to-buffer buffer)))

(defun tutor--region ()
  "The text of the active region, or nil."
  (and (use-region-p)
       (buffer-substring-no-properties (region-beginning) (region-end))))

;;; Commands

;;;###autoload
(defun tutor-explain (text)
  "Teach a lesson on TEXT, the region, written in `tutor-language'."
  (interactive (list (tutor--region)))
  (tutor--teach text tutor-lesson-task))

;;;###autoload
(defun tutor-translate (text)
  "Translate TEXT, the region, into `tutor-language' and teach a lesson on it."
  (interactive (list (tutor--region)))
  (tutor--teach text tutor-translation-task))

;;;###autoload (autoload 'tutor "tutor" nil t)
(transient-define-prefix tutor ()
  "Teach a lesson on the selected text."
  ["El tutor"
   (tutor--infix-language)
   (gptel--infix-provider :key "m"
                          :variable tutor-model
                          :backend tutor-backend
                          :set-value tutor--set-model
                          :init-value tutor--init-model)]
  ["The selection"
   ("RET" "Explain" tutor-explain)
   ("t" "Translate, then explain" tutor-translate)]
  ;; Return arrives as <return>, and Emacs turns it into RET only while no
  ;; active map binds <return>; evil's org maps do.
  [:hide always
   ("<return>" "Explain" tutor-explain)]
  (interactive)
  ;; gptel starts without a backend, and its picker fails to draw one
  (gptel--sanitize-model)
  (transient-setup 'tutor))

(provide 'tutor)
;;; tutor.el ends here
