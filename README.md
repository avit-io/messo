# Messo

Un modello locale che agisce sul mondo solo per mezzo di [Concione](https://github.com/avit-io/concione).
Gli si dà un compito, e può fare una cosa sola: scrivere messaggi ai repository, che rispondono da
sé. Il messo comunale porta gli atti e non li firma.

È scritto in Emacs Lisp sopra [Sinopia](https://github.com/avit-io/sinopia): si usa da riga di
comando, e si carica in Emacs con `(require 'messo)`, dove `M-x messo` fa lo stesso in un buffer.

```
$ messo "che versione ha shop in staging? se è la 1.0 costruiscila"
(sent (shop/version (env . "staging")))
(step (shop/version (env . "staging")) (answered "1.0"))
(sent (shop/build (version . "1.0")))
(proposed "(shop/build (version . \"1.0\"))")
would run docker build
(step (shop/build (version . "1.0")) (predicted "shop:1.0"))
(waiting "messo --approve sends it, messo --refuse does not")
$ messo --approve
(sent (shop/build (version . "1.0")))
…
(step (shop/build (version . "1.0")) (answered "shop:1.0"))
(say "shop 1.0 è costruita: shop:1.0.")
```

## Tre guinzagli

| che cosa       | come                                                                                      |
|----------------|-------------------------------------------------------------------------------------------|
| la grammatica  | ciò che il modello scrive è campionato nella grammatica dei messaggi (GBNF di llama.cpp), fatta da `(catalog)` e `(verbs OGGETTO)`: non può scrivere altro, nemmeno a un verbo che non c'è |
| il piano       | messo esegue due comandi, `concione` e la `curl` verso il modello, e legge e scrive un file, la sessione; ogni altro effetto è rifiutato (`messo-leash`) |
| chi decide     | ogni messaggio va prima a secco: ciò che legge ha risposta lì; ciò che cambierebbe qualcosa aspetta te, con la previsione di Concione. Il `--yes` lo dai tu, con `--approve`: il modello non ce l'ha |

## Provarlo

Serve llama-server, di [llama.cpp](https://github.com/ggml-org/llama.cpp), con un modello Qwen in
GGUF. Su un notebook va bene Qwen3.5 9B in Q4_K_M, circa 6 GB:

```sh
llama-server -m Qwen3.5-9B-Q4_K_M.gguf -c 16384 --port 8080
```

e un Concione che sappia `(verbs OGGETTO)` ([avit-io/concione#3](https://github.com/avit-io/concione/pull/3)),
fatto proprio con un catalogo (`concione.lib.concione`). Poi:

```sh
messo "il compito"            # comincia; la sessione è messo.eld
messo --approve               # manda il messaggio che aspetta
messo --refuse                # non lo manda, e il modello lo sa
messo                         # va avanti con la sessione
messo --think "il compito"    # il modello pensa prima di ogni messaggio: meglio, e più lento
```

Le opzioni: `--server` (dov'è llama-server, `http://127.0.0.1:8080`), `--concione` (il comando,
`concione`), `--session` (il file, `messo.eld`), `--turns` (quanti messaggi può scrivere in una
chiamata, 12).

I codici d'uscita: 0 il modello ha detto le sue ultime parole, 1 qualcosa non va, 2 la chiamata è
sbagliata, 3 un messaggio aspetta te, 4 i messaggi sono finiti.

Con Nix, `concione` è quello che gli si dà:

```nix
messo.lib.messo pkgs { concione = il-tuo-concione; }
```

## In Emacs

La cartella `lisp/` nel `load-path`, con quella di Sinopia, oppure il pacchetto `emacs` del flake.
`M-x messo` chiede il compito e scrive in `*messo*`; un messaggio che cambierebbe qualcosa lo
chiede con `y-or-n-p`. Le variabili sono nel gruppo `messo` (`M-x customize-group`).
Per ora è sincrono: Emacs aspetta il modello.

## Com'è fatto

| che cosa                       | dove                     |
|--------------------------------|--------------------------|
| la grammatica dei messaggi     | `lisp/messo-grammar.el`  |
| il prompt, la richiesta, la risposta | `lisp/messo-model.el` |
| i giri, il guinzaglio, la sessione, `M-x messo` | `lisp/messo.el` |
| lo script                      | `bin/messo.el`           |

Il prompt comincia con ciò che non cambia, le regole e il catalogo, e poi il compito:
llama-server tiene ciò che ha letto, e ogni giro legge solo le righe nuove. Il modello vede le
righe di Lisp di Concione, non ciò che un verbo stampa mentre gira.

## Le prove

`nix flake check`, o `make test` con Sinopia clonato accanto. `make run ARGS='"il compito"'`
lo prova senza Nix.

Non è ancora stato provato contro un llama-server vero: le prove usano un modello finto, e la
grammatica non è passata dal validatore di llama.cpp.
