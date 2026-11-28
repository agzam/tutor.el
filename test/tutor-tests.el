;;; tutor-tests.el --- Tests for tutor.el -*- lexical-binding: t; no-byte-compile: t; -*-
;;
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;;; Commentary:
;; The prompt, the lesson buffer and the menu, against the real gptel and
;; transient with `gptel-request' and `gptel-abort' faked.  No network.
;;
;;; Code:

(require 'buttercup)
(require 'gptel-openai)
(require 'tutor)

(defvar tutor-tests--chat
  (gptel--make-openai :name "Chat" :models '(chat-model other-model))
  "The backend gptel's own chats stand on in the specs.")

(defvar tutor-tests--menu
  (gptel--make-openai :name "Menu" :models '(menu-model))
  "The backend picked in the tutor's menu in the specs.")

(defvar tutor-tests--requests nil
  "Every faked request as (PROMPT BUFFER ARGS), newest first.")

(defvar tutor-tests--aborted nil
  "Every buffer the faked `gptel-abort' received, newest first.")

(defvar tutor-tests--shown nil
  "The buffer the last command asked `pop-to-buffer' to show.")

(defmacro tutor-tests--with-models (&rest body)
  "Run BODY with gptel on its chat model and the tutor on one of its own."
  (declare (indent 0))
  `(let ((gptel-backend tutor-tests--chat)
         (gptel-model 'chat-model)
         (tutor-backend tutor-tests--menu)
         (tutor-model 'menu-model)
         (tutor-language "Spanish"))
     ,@body))

(defun tutor-tests--fake-gptel ()
  "Record requests, aborts and the buffer shown instead of acting on them."
  (setq tutor-tests--requests nil
        tutor-tests--aborted nil
        tutor-tests--shown nil)
  (spy-on 'gptel-request :and-call-fake
          (lambda (prompt &rest args)
            (push (list prompt (current-buffer) args) tutor-tests--requests)))
  (spy-on 'gptel-abort :and-call-fake
          (lambda (buffer) (push buffer tutor-tests--aborted)))
  (spy-on 'pop-to-buffer :and-call-fake
          (lambda (buffer &rest _) (setq tutor-tests--shown buffer))))

(defun tutor-tests--kill-lessons ()
  "Kill every lesson buffer the specs left behind."
  (dolist (buffer (buffer-list))
    (when (eq (buffer-local-value 'major-mode buffer) 'tutor-mode)
      (kill-buffer buffer))))

(defun tutor-tests--stream (call &rest responses)
  "Feed RESPONSES, as gptel streams them, to the callback of request CALL."
  (pcase-let ((`(,_prompt ,buffer ,args) call))
    (dolist (response responses)
      (funcall (plist-get args :callback) response
               (list :buffer buffer :context (plist-get args :context)
                     :stream t)))))

(defun tutor-tests--text (buffer)
  "The text of BUFFER."
  (with-current-buffer buffer (buffer-string)))

(defun tutor-tests--suffix (command)
  "The object of COMMAND in the menu that is set up now."
  (seq-find (lambda (obj) (eq (oref obj command) command)) transient--suffixes))

(describe "tutor--system-prompt"
  (it "names the language everywhere and leaves no placeholder"
    (let ((prompt (tutor--system-prompt "French" tutor-lesson-task)))
      (expect prompt :to-match "\\`You are a French teacher")
      (expect prompt :to-match "The user message is a French text")
      (expect prompt :to-match "Speak only French")
      (expect prompt :not :to-match "[{}]")))

  (it "adds the notes of the language, whatever its letter case"
    (dolist (language '("Spanish" "spanish"))
      (let ((prompt (tutor--system-prompt language tutor-lesson-task)))
        (expect prompt :to-match "Notes for Spanish:")
        (expect prompt :to-match "Ayer mi hermana compró un carro nuevo"))))

  (it "ends on the rules for a language without notes"
    (let ((prompt (tutor--system-prompt "French" tutor-lesson-task)))
      (expect prompt :not :to-match "Notes for")
      (expect prompt :to-match "not everything it can do\\.\\'")))

  (it "opens a translation with the translation task"
    (let ((prompt (tutor--system-prompt "French" tutor-translation-task)))
      (expect prompt :to-match "First translate it into natural French")
      (expect prompt :not :to-match "The user message is a French text")))

  (it "follows the customized pieces"
    (let ((tutor-prompt "{task} | {language} | {notes}")
          (tutor-language-notes '(("Klingon" . "notes in {language}"))))
      (expect (tutor--system-prompt "Klingon" "teach {language}")
              :to-equal "teach Klingon | Klingon | notes in Klingon"))))

(describe "tutor-explain"
  :var (src)
  (before-each
    (tutor-tests--fake-gptel)
    (setq src (generate-new-buffer "tutor-src")))
  (after-each
    (kill-buffer src)
    (tutor-tests--kill-lessons))

  (it "refuses to run without a selection"
    (with-current-buffer src
      (insert "Hola.")
      (expect (call-interactively #'tutor-explain) :to-throw 'user-error))
    (expect tutor-tests--requests :to-be nil))

  (it "refuses a blank selection"
    (expect (tutor-explain " \n") :to-throw 'user-error)
    (expect tutor-tests--requests :to-be nil))

  (it "sends the selection from the lesson buffer of the language and model"
    (with-current-buffer src
      (insert "Hola. Las fuertes lluvias continuarán.")
      (tutor-tests--with-models
        (let ((transient-mark-mode t))
          (push-mark 7 t t)
          (goto-char (point-max))
          (call-interactively #'tutor-explain)
          (expect (region-active-p) :to-be nil))
        ;; gptel's own model stays where the chat left it
        (expect (list gptel-backend gptel-model)
                :to-equal (list tutor-tests--chat 'chat-model))))
    (pcase-let ((`(,prompt ,from ,args) (car tutor-tests--requests))
                (shown tutor-tests--shown))
      (expect prompt :to-equal "Las fuertes lluvias continuarán.")
      (expect from :to-be shown)
      (expect (plist-get args :system)
              :to-equal (tutor--system-prompt "Spanish" tutor-lesson-task))
      (expect (plist-get args :stream) :to-be t)
      (expect (plist-get args :callback) :to-be #'tutor--callback)
      (expect (plist-get args :context)
              :to-be (buffer-local-value 'tutor--request shown))
      (expect (buffer-name shown) :to-equal "*Spanish lesson: menu-model*")
      (with-current-buffer shown
        (expect major-mode :to-be 'tutor-mode)
        ;; the request reads the model from this buffer: the menu's
        (expect gptel-model :to-be 'menu-model)
        (expect gptel-backend :to-be tutor-tests--menu)
        (expect header-line-format :to-equal " menu-model  waiting"))))

  (it "uses gptel's own model while the menu has none"
    (tutor-tests--with-models
      (let ((tutor-backend nil)
            (tutor-model nil))
        (tutor-explain "Hola.")))
    (expect (buffer-name tutor-tests--shown)
            :to-equal "*Spanish lesson: chat-model*")
    (expect (buffer-local-value 'gptel-backend tutor-tests--shown)
            :to-be tutor-tests--chat)
    (expect (buffer-local-value 'gptel-model tutor-tests--shown)
            :to-be 'chat-model))

  ;; gptel ships with no backend; it settles on one when it first needs it
  (it "lets gptel settle on a backend when none is set up"
    (let ((gptel--known-backends (list (cons "Menu" tutor-tests--menu)))
          (gptel-backend nil)
          (gptel-model nil)
          (tutor-backend nil)
          (tutor-model nil))
      (tutor-explain "Hola."))
    (expect (buffer-name tutor-tests--shown)
            :to-equal "*Spanish lesson: menu-model*")
    (expect (buffer-local-value 'gptel-backend tutor-tests--shown)
            :to-be tutor-tests--menu))

  (it "teaches the language picked"
    (tutor-tests--with-models
      (let ((tutor-language "French"))
        (tutor-explain "Bonjour.")))
    (expect (buffer-name tutor-tests--shown)
            :to-equal "*French lesson: menu-model*")
    (expect (plist-get (nth 2 (car tutor-tests--requests)) :system)
            :to-match "\\`You are a French teacher"))

  (it "replaces the lesson of the same model and stops its request"
    (tutor-tests--with-models
      (tutor-explain "Uno.")
      (let ((first (car tutor-tests--requests))
            (shown tutor-tests--shown))
        (tutor-tests--stream first "Primera ")
        (expect (tutor-tests--text shown) :to-equal "Primera ")
        (tutor-explain "Dos.")
        (expect tutor-tests--aborted :to-equal (list shown))
        (expect (tutor-tests--text shown) :to-equal "")
        ;; a chunk of the stopped request arrives late
        (tutor-tests--stream first "tarde")
        (expect (tutor-tests--text shown) :to-equal "")
        (tutor-tests--stream (car tutor-tests--requests) "Segunda." t)
        (expect (tutor-tests--text shown) :to-equal "Segunda.")
        (expect (buffer-local-value 'header-line-format shown)
                :to-equal " menu-model  done")))))

(describe "tutor-translate"
  :var (src)
  (before-each
    (tutor-tests--fake-gptel)
    (setq src (generate-new-buffer "tutor-src")))
  (after-each
    (kill-buffer src)
    (tutor-tests--kill-lessons))

  (it "refuses to run without a selection"
    (with-current-buffer src
      (insert "Hello.")
      (expect (call-interactively #'tutor-translate) :to-throw 'user-error))
    (expect tutor-tests--requests :to-be nil))

  (it "sends the selection with the translation task ahead of the lesson"
    (with-current-buffer src
      (insert "Heavy rain will continue.")
      (tutor-tests--with-models
        (let ((transient-mark-mode t))
          (push-mark (point-min) t t)
          (goto-char (point-max))
          (call-interactively #'tutor-translate)
          (expect (region-active-p) :to-be nil))))
    (pcase-let ((`(,prompt ,from ,args) (car tutor-tests--requests)))
      (expect prompt :to-equal "Heavy rain will continue.")
      (expect from :to-be tutor-tests--shown)
      (expect (plist-get args :system)
              :to-equal (tutor--system-prompt "Spanish" tutor-translation-task))
      (expect (plist-get args :system)
              :to-match "First translate it into natural Spanish"))
    (expect (buffer-name tutor-tests--shown)
            :to-equal "*Spanish lesson: menu-model*")))

(describe "tutor--callback"
  :var (buf request)
  (before-each
    (tutor-tests--fake-gptel)
    (setq buf (generate-new-buffer "tutor-lesson")
          request (list :text "x"))
    (with-current-buffer buf
      (tutor-mode)
      (setq-local gptel-model 'm)
      (setq tutor--request request
            header-line-format " m  waiting")))
  (after-each
    (when (buffer-live-p buf)
      (kill-buffer buf)))

  (it "appends streamed chunks to the read-only buffer, then closes on t"
    (dolist (chunk '("Hola, " "mundo."))
      (tutor--callback chunk (list :buffer buf :context request :stream t)))
    (with-current-buffer buf
      (expect (buffer-string) :to-equal "Hola, mundo.")
      (expect buffer-read-only :to-be t)
      (expect header-line-format :to-equal " m  writing")
      (expect tutor--request :to-be request)
      ;; the reader stays at the top while the lesson grows
      (expect (point) :to-equal (point-min)))
    (tutor--callback t (list :buffer buf :context request :stream t))
    (with-current-buffer buf
      (expect header-line-format :to-equal " m  done")
      (expect tutor--request :to-be nil)))

  (it "closes at once on an answer that was not streamed"
    (tutor--callback "Todo." (list :buffer buf :context request))
    (with-current-buffer buf
      (expect (buffer-string) :to-equal "Todo.")
      (expect header-line-format :to-equal " m  done")
      (expect tutor--request :to-be nil)))

  (it "skips reasoning chunks"
    (tutor--callback '(reasoning . "hmm")
                     (list :buffer buf :context request :stream t))
    (with-current-buffer buf
      (expect (buffer-string) :to-equal "")
      (expect header-line-format :to-equal " m  waiting")
      (expect tutor--request :to-be request)))

  (it "shows a failure with its status"
    (tutor--callback nil (list :buffer buf :context request
                               :status "429 Too Many"))
    (with-current-buffer buf
      (expect header-line-format :to-equal " m  failed: 429 Too Many")
      (expect tutor--request :to-be nil)))

  (it "marks a stopped request"
    (tutor--callback 'abort (list :buffer buf :context request))
    (with-current-buffer buf
      (expect header-line-format :to-equal " m  stopped")
      (expect tutor--request :to-be nil)))

  (it "ignores an answer of another request"
    (tutor--callback "viejo" (list :buffer buf :context (list :text "x")))
    (with-current-buffer buf
      (expect (buffer-string) :to-equal "")
      (expect header-line-format :to-equal " m  waiting")))

  (it "drops an answer whose buffer is gone"
    (with-current-buffer buf (setq tutor--request nil))
    (kill-buffer buf)
    (expect (tutor--callback "tarde" (list :buffer buf :context request))
            :to-be nil)))

(describe "tutor-mode"
  :var (buf)
  (before-each
    (tutor-tests--fake-gptel)
    (setq buf (generate-new-buffer "tutor-lesson"))
    (with-current-buffer buf (tutor-mode)))
  (after-each
    (when (buffer-live-p buf) (kill-buffer buf)))

  (it "is a read-only special mode that wraps long lines and quits on q"
    (expect (provided-mode-derived-p 'tutor-mode 'special-mode) :to-be-truthy)
    (with-current-buffer buf
      (expect buffer-read-only :to-be t)
      (expect visual-line-mode :to-be t)
      (expect (key-binding "q") :to-be 'quit-window)))

  (it "sends its requests without tools, context or reasoning"
    (with-current-buffer buf
      (expect (list gptel-use-tools gptel-use-context gptel-include-reasoning)
              :to-equal '(nil nil nil))))

  (it "stops its request when the buffer is killed"
    (with-current-buffer buf (setq tutor--request (list :text "x")))
    (kill-buffer buf)
    (expect tutor-tests--aborted :to-equal (list buf)))

  (it "asks gptel for nothing when killed with no request running"
    (kill-buffer buf)
    (expect tutor-tests--aborted :to-be nil)))

(describe "tutor, the menu layout"
  ;; transient clones gptel's picker with these args, so a pick in this
  ;; menu writes its own variables and never gptel-model
  (it "keys gptel's model picker on m and points it at its own variables"
    (let ((spec (cdr (transient-get-suffix 'tutor 'gptel--infix-provider))))
      (expect (plist-get spec :key) :to-equal "m")
      (expect (plist-get spec :variable) :to-be 'tutor-model)
      (expect (plist-get spec :backend) :to-be 'tutor-backend)
      (expect (plist-get spec :set-value) :to-be 'tutor--set-model)
      (expect (plist-get spec :init-value) :to-be 'tutor--init-model)))

  (it "picks the language on l"
    (expect (transient-get-suffix 'tutor 'tutor--infix-language)
            :to-be-truthy)
    (let ((infix (get 'tutor--infix-language 'transient--suffix)))
      (expect (oref infix key) :to-equal "l")
      (expect (oref infix variable) :to-be 'tutor-language)))

  ;; Return arrives as <return>, which only falls back to RET while no
  ;; active map binds <return>; evil's org maps do, so both are keyed.
  (it "explains from RET and from <return>, and translates from t"
    (dolist (key '("RET" "<return>"))
      (expect (plist-get (cdr (transient-get-suffix 'tutor key)) :command)
              :to-be 'tutor-explain))
    (expect (plist-get (cdr (transient-get-suffix 'tutor "t")) :command)
            :to-be 'tutor-translate)))

;; The menu leans on gptel's picker, an internal of gptel.  These specs set
;; the real menu up, so they fail first when that picker changes.
(describe "tutor, the menu on screen"
  (after-each
    (ignore-errors (transient--emergency-exit)))

  (it "draws the model gptel settles on when it has no backend yet"
    (let ((gptel--known-backends (list (cons "Chat" tutor-tests--chat)))
          (gptel-backend nil)
          (gptel-model nil)
          (tutor-backend nil)
          (tutor-model nil))
      (with-temp-buffer
        (call-interactively #'tutor)
        (expect (substring-no-properties
                 (transient-format-value
                  (tutor-tests--suffix 'gptel--infix-provider)))
                :to-equal "Chat:chat-model")
        (expect (list tutor-backend tutor-model)
                :to-equal (list tutor-tests--chat 'chat-model)))))

  (it "shows the language, the model and both actions, and hides <return>"
    (tutor-tests--with-models
      (with-temp-buffer
        (call-interactively #'tutor)
        (let ((menu (with-current-buffer transient--buffer-name
                      (substring-no-properties (buffer-string)))))
          (expect menu :to-match "l +Language +\"Spanish\"")
          (expect menu :to-match "m +Model +Menu:menu-model")
          (expect menu :to-match "RET +Explain")
          (expect menu :to-match "t +Translate, then explain")
          (expect menu :not :to-match "<return>")))))

  (it "keeps a model pick to the lessons and leaves gptel's model alone"
    (tutor-tests--with-models
      (with-temp-buffer
        (call-interactively #'tutor)
        (transient-infix-set (tutor-tests--suffix 'gptel--infix-provider)
                             (list tutor-tests--chat 'other-model))
        (expect (list tutor-backend tutor-model)
                :to-equal (list tutor-tests--chat 'other-model))
        (expect (list gptel-backend gptel-model)
                :to-equal (list tutor-tests--chat 'chat-model))
        (expect (local-variable-p 'tutor-model) :to-be nil))))

  (it "changes the language from its infix"
    (tutor-tests--with-models
      (with-temp-buffer
        (call-interactively #'tutor)
        (transient-infix-set (tutor-tests--suffix 'tutor--infix-language)
                             "French")
        (expect tutor-language :to-equal "French")))))

(describe "tutor--read-language"
  (it "offers the languages and keeps the current one on an empty answer"
    (spy-on 'completing-read :and-return-value "French")
    (let ((tutor-language "Spanish")
          (tutor-languages '("Spanish" "French")))
      (expect (tutor--read-language "Language: ") :to-equal "French")
      (expect 'completing-read :to-have-been-called-with
              "Language: " '("Spanish" "French") nil nil nil
              'tutor-language-history "Spanish"))))

(describe "tutor--set-model"
  (it "sets the global value even when gptel-menu asks for buffer scope"
    (let ((tutor-model 'before))
      (with-temp-buffer
        (tutor--set-model 'tutor-model 'picked t)
        (expect (local-variable-p 'tutor-model) :to-be nil)
        (expect (default-value 'tutor-model) :to-be 'picked)))))

(describe "tutor--init-model"
  (it "starts the lesson model as a copy of gptel's and keeps it after"
    (let ((gptel-backend tutor-tests--chat)
          (gptel-model 'chat-model)
          (tutor-backend nil)
          (tutor-model nil)
          (obj (transient-lisp-variable)))
      (tutor--init-model obj)
      (expect (list tutor-backend tutor-model)
              :to-equal (list tutor-tests--chat 'chat-model))
      (expect (oref obj value) :to-be 'chat-model)
      ;; a later change of gptel's model leaves the lesson's copy alone
      (setq gptel-model 'other-model)
      (tutor--init-model obj)
      (expect tutor-model :to-be 'chat-model))))

;;; tutor-tests.el ends here
