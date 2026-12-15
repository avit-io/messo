# Messo

Un modello locale che agisce sul mondo solo per mezzo di [Concione](https://github.com/avit-io/concione).
Gli si dà un compito, e può fare una cosa sola: scrivere messaggi ai repository, che rispondono da
sé. Il messo comunale porta gli atti e non li firma.

È scritto in Emacs Lisp sopra [Sinopia](https://github.com/avit-io/sinopia): si usa da riga di
comando, e si carica in Emacs con `(require 'messo)`, dove `M-x messo` fa lo stesso in un buffer.

```
$ messo --at shop=main "che versione ha shop in staging? se è la 1.0 costruiscila"
(sent (shop/version :at "main" :env "staging"))
(step (shop/version :env "staging") (at "0123…") (answered "1.0"))
(sent (shop/build :at "main" :version "1.0"))
(proposed "(shop/build :at \"main\" :version \"1.0\")")
would run docker build
(step (shop/build :version "1.0") (at "0123…") (predicted "shop:1.0"))
(waiting "messo --approve sends it, messo --refuse does not")
$ messo --approve
(sent (shop/build :at "main" :version "1.0"))
…
(step (shop/build :version "1.0") (at "0123…") (answered "shop:1.0"))
(say "shop 1.0 è costruita: shop:1.0.")
```

## Tre guinzagli

| che cosa       | come                                                                                      |
|----------------|-------------------------------------------------------------------------------------------|
| la grammatica  | ciò che il modello scrive è campionato nella grammatica dei messaggi (GBNF di llama.cpp), fatta da `(catalog)` e `(verbs OGGETTO :at RAMO)`: non può scrivere altro, nemmeno a un verbo che non c'è o a un altro ramo, né un valore fuori dal tipo della sua parola |
| il piano       | messo esegue due comandi, `concione` e la `curl` verso il modello, e legge e scrive un file, la sessione; ogni altro effetto è rifiutato (`messo-leash`) |
| chi decide     | ogni messaggio va prima a secco: ciò che legge ha risposta lì; ciò che cambierebbe qualcosa aspetta te, con la previsione di Concione. Il `--yes` lo dai tu, con `--approve`: il modello non ce l'ha |

## I tipi dei valori

Una parola di un verbo ha un tipo (`concione-type`, nel protocollo dei verbi di Concione), e
la descrizione del verbo porta le dichiarazioni dei tipi che usa:

```elisp
:asks ((env environment) (what target) (replicas nat))
:types ((environment (staging) (prod))
        (target (branch (name string)) (commit (rev commit)))
        (commit :string (= 40 (any "0-9a-f"))))
```

La grammatica tiene ogni valore al suo tipo: una somma è uno dei suoi costruttori, scritto in
Lisp dentro la stringa del messaggio, `:what "(commit \"0123…\")"`; un `nat` sono cifre;
una stringa con una forma la rispetta, se la forma è scritta con le parti di `rx` che la
grammatica conosce, e altrimenti è libera e la rifiuta il verbo. Una forma non si valuta mai.
I tipi sono di un oggetto: quelli di due oggetti non si incontrano.

## Chiedere invece di indovinare

Se il compito tace qualcosa che serve, come l'ambiente, il modello scrive `(ask "…")`: messo
si ferma con 5, e la risposta gli torna come `(human "…")`.

```
$ messo --at shop=main "riavvia shop"
(ask "In quale ambiente, staging o prod?")
(waiting "messo --answer TEXT answers it")
$ messo --answer staging
(human "staging")
…
```

## Provarlo

Serve llama-server, di [llama.cpp](https://github.com/ggml-org/llama.cpp), con un modello Qwen in
GGUF. Su un notebook va bene Qwen3.5 9B in Q4_K_M, circa 6 GB:

```sh
llama-server -m Qwen3.5-9B-Q4_K_M.gguf -c 16384 --port 8080
```

e un Concione fatto proprio con un catalogo (`concione.lib.concione`). A che ramo si chiede ogni
oggetto lo dice chi lancia messo, con `--at OGGETTO=RAMO`, una volta per oggetto: i verbi di un
oggetto senza ramo non si chiedono, e messo lo dice. Poi:

```sh
messo --at shop=main --at infra=main "il compito"   # comincia; la sessione è messo.eld
messo --approve               # manda il messaggio che aspetta
messo --refuse                # non lo manda, e il modello lo sa
messo --answer staging        # risponde alla domanda che aspetta
messo                         # va avanti con la sessione
messo --at shop=main --think "il compito"   # il modello pensa prima di ogni messaggio: meglio, e più lento
```

Le opzioni: `--server` (dov'è llama-server, `http://127.0.0.1:8080`), `--concione` (il comando,
`concione`), `--session` (il file, `messo.eld`), `--turns` (quanti messaggi può scrivere in una
chiamata, 12). Una sessione che va avanti tiene i suoi rami: `--at` va solo col compito. In Emacs i
rami sono in `messo-at`.

I codici d'uscita: 0 il modello ha detto le sue ultime parole, 1 qualcosa non va, 2 la chiamata è
sbagliata, 3 un messaggio aspetta te, 4 i messaggi sono finiti, 5 una domanda aspetta te.

Con Nix, `concione` è quello che gli si dà:

```nix
messo.lib.messo pkgs { concione = il-tuo-concione; }
```

## In Emacs

La cartella `lisp/` nel `load-path`, con quella di Sinopia, oppure il pacchetto `emacs` del flake.
`M-x messo` chiede il compito e scrive in `*messo*`; un messaggio che cambierebbe qualcosa lo
chiede con `y-or-n-p`, una domanda del modello con `read-string`. Le variabili sono nel gruppo `messo` (`M-x customize-group`).
Per ora è sincrono: Emacs aspetta il modello.

## Com'è fatto

| che cosa                       | dove                     |
|--------------------------------|--------------------------|
| la grammatica dei messaggi     | `lisp/messo-grammar.el`  |
| il prompt, la richiesta, la risposta | `lisp/messo-model.el` |
| i giri, il guinzaglio, la sessione, `M-x messo` | `lisp/messo.el` |
| lo script                      | `bin/messo.el`           |

Di Concione messo legge solo l'uscita standard, i valori: un passo è `(step MESSAGGIO (at COMMIT)
(answered VALORE))`. Il racconto, l'errore standard, va a chi guarda, e a secco il codice 3
(`(unpredictable)`) non è un fallimento: è un messaggio che cambierebbe qualcosa, e aspetta te.

Il prompt comincia con ciò che non cambia, le regole e il catalogo, e poi il compito:
llama-server tiene ciò che ha letto, e ogni giro legge solo le righe nuove. Il modello vede le
righe di Lisp di Concione, non ciò che un verbo stampa mentre gira.

## Le prove

`nix flake check`, o `make test` con Sinopia clonato accanto. `make run ARGS='"il compito"'`
lo prova senza Nix.

Non è ancora stato provato contro un llama-server vero: le prove usano un modello finto, e la
grammatica non è passata dal validatore di llama.cpp.
