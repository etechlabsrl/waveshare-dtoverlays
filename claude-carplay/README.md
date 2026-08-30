# Claude in auto — CarPlay + voce

App iOS per parlare con un agent Claude mentre guidi: detti la richiesta, la
sintesi vocale ti legge la risposta, e il ciclo riparte da solo senza toccare
niente.

---

## Leggi prima questo

Tre cose che cambiano cosa puoi farci davvero.

### 1. CarPlay richiede un'autorizzazione di Apple

CarPlay non accetta app arbitrarie. Apple ammette solo alcune categorie (audio,
comunicazione, navigazione, ricarica EV, parcheggio, driving task, ordinazione
cibo) e la scena CarPlay si attiva solo con un *entitlement* che va richiesto e
approvato caso per caso. Un assistente di programmazione non rientra in nessuna
categoria: la strada praticabile è presentarla come app di **comunicazione**,
ed è quella dichiarata in `App/ClaudeCarPlay.entitlements`.

Cosa significa in pratica:

| Contesto | Schermo CarPlay | Voce |
| --- | --- | --- |
| Simulatore CarPlay in Xcode | funziona | funziona |
| Device tuo, entitlement approvato | funziona | funziona |
| Device tuo, senza entitlement | **non si connette** | funziona lo stesso |

L'ultima riga è il punto importante: **il loop vocale non dipende da CarPlay**.
Senza entitlement l'app resta un'app iPhone normale, l'audio esce dalle casse
dell'auto via Bluetooth o cavo, e tu la usi a voce identicamente — semplicemente
non vedi nulla sullo schermo del cruscotto. Se l'entitlement non arriva mai,
l'app funziona comunque.

### 2. Il backend non è "Claude Code on the web"

Claude Code on the web **non espone un'API REST pubblica**. Gli unici accessi
programmatici sono la CLI `claude --cloud` — che richiede un computer, non un
iPhone — e l'API delle Routine. Non è pilotabile da un'app mobile.

Questa app usa quindi la **Managed Agents API** (`api.anthropic.com/v1/sessions`),
che è l'equivalente programmatico: sessioni persistenti, container sandbox con
bash e accesso ai file, repository GitHub montato, stream SSE degli eventi. La
differenza rispetto a claude.ai/code è dove vivono le sessioni e come si
autentica (API key invece del login claude.ai).

Se ti serve davvero continuare le sessioni che vedi su claude.ai, serve un
piccolo server ponte sul tuo Mac che pilota la CLI: è un'architettura diversa,
non un'opzione di configurazione.

### 3. Questo codice non è stato compilato

È stato scritto in un container Linux, dove non esistono né Swift né Xcode né i
framework Apple. La logica pura (`ClaudeAgentKit`) ha una suite di test e i suoi
algoritmi sono stati verificati caso per caso; il livello iOS — audio,
riconoscimento, sintesi, CarPlay — è scritto contro le API documentate ma **non
è mai passato da un compilatore**. Aspettati di dover sistemare qualche errore
alla prima build.

---

## Architettura

```
   voce  ──▶ SFSpeechRecognizer ──▶ VoiceCommandRouter
                                         │
                     comando locale ◀────┤────▶ user.message
                  (ferma/ripeti/…)       │             │
                                         │             ▼
                                         │   POST /v1/sessions/{id}/events
                                         │             │
   casse ◀── AVSpeechSynthesizer ◀── SpeechChunker ◀── SSE  GET …/events/stream
```

| Componente | Ruolo |
| --- | --- |
| `ClaudeAgentKit` | Logica pura, senza dipendenze Apple: client HTTP/SSE, decoder eventi, chunker vocale, router comandi. Testabile con `swift test`. |
| `App/VoiceLoopController` | La macchina a stati del ciclo: ascolta → invia → riceve → parla → riascolta. |
| `App/CarPlaySceneDelegate` | Lo schermo dell'auto: lista comandi e modale vocale. |
| `App/ContentView` | Schermata iPhone: configurazione e trascrizione. |

Due scelte di progetto che vale la pena conoscere prima di modificare il codice:

**Il turno finisce quando l'agent è idle *e* la sintesi ha finito.** Un singolo
turno può produrre più messaggi attorno alle chiamate a tool, quindi la coda che
si svuota a metà turno non significa niente. Sono due condizioni, non una.

**Il chunker vocale butta via più di quanto tiene.** Un blocco di codice diventa
"Blocco di codice, 12 righe, in swift"; un URL diventa "un link". Leggere ad alta
voce ottanta righe di Swift mentre guidi non è una feature degradata, è un
pericolo. Lo stesso vale per il system prompt in `scripts/setup-agent.sh`, che
impone risposte di due o tre frasi senza markdown: è la leva più efficace che
esista su questa app.

---

## Setup

Servono un Mac con Xcode 15+, [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`brew install xcodegen`), `jq`, e una API key Anthropic.

```bash
# 1. Crea agent ed environment (una volta sola). Stampa i due ID.
export ANTHROPIC_API_KEY=sk-ant-...
./scripts/setup-agent.sh

# 2. Genera il progetto Xcode
xcodegen generate

# 3. Test della logica pura
cd ClaudeAgentKit && swift test

# 4. Apri e compila
open ClaudeCarPlay.xcodeproj
```

Poi apri l'app sull'iPhone e inserisci in Impostazioni: API key, Agent ID,
Environment ID, e opzionalmente repository GitHub e token. **Nessun segreto è
compilato nel binario**: la chiave la incolli tu e finisce nel Keychain del
dispositivo (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, quindi
leggibile a schermo bloccato ma mai sincronizzata altrove).

Per provare la scena CarPlay senza hardware: Xcode → Simulatore → I/O →
External Displays → CarPlay.

---

## Comandi vocali

Riconosciuti localmente, prima che qualunque cosa arrivi a Claude:

| Dici | Effetto |
| --- | --- |
| ferma, basta, stop, zitto | Interrompe la lettura, tiene la risposta |
| continua, vai avanti, prosegui | Riprende da dove si era fermato |
| ripeti, non ho capito, di nuovo | Rilegge l'ultima risposta dall'inizio |
| annulla, interrompi, lascia stare | Ferma il lavoro dell'agent (`user.interrupt`) |
| nuova sessione, ricomincia, azzera | Butta via la sessione e ne apre una nuova |

Qualunque altra cosa viene inviata a Claude come messaggio.

Il riconoscimento è volutamente rigido: guarda solo le **ultime parole** della
frase e pretende una corrispondenza esatta. Con un semplice "contiene", la frase
*"non fermarti finché i test non passano"* fermerebbe la riproduzione — ed è
esattamente il tipo di bug che non puoi debuggare a 130 all'ora. C'è un test che
copre proprio quel caso.

### Interruzione mentre parla (barge-in)

Mentre la sintesi parla, il microfono resta aperto ma accetta **solo** i comandi
di riproduzione. Funziona perché la sessione audio usa `.voiceChat`, che attiva
la cancellazione d'eco: senza, l'app sentirebbe sé stessa e litigherebbe da sola.

Il prezzo è reale: in Bluetooth questo blocca l'auto sul profilo hands-free, e
la voce sintetizzata suona come una telefonata invece che come musica. Su CarPlay
via cavo il problema non si pone. Se preferisci la qualità audio, disattiva
"Interrompi a voce mentre parla" nelle impostazioni.

---

## Autonomia piena — cosa hai scelto

L'agent creato da `setup-agent.sh` gira con l'intero toolset (bash, lettura e
scrittura file) **senza conferme**. Detto in chiaro: una frase mal trascritta
diventa un comando eseguito su un repository reale, e non te ne accorgi finché
non guardi il diff.

Tre difese che ti consiglio di tenere, nessuna delle quali limita l'uso normale:

1. **Lavora su un branch dedicato.** Il repo viene montato nella sandbox della
   sessione; un branch sbagliato è recuperabile, `master` un po' meno.
2. **Metti un budget alla sessione.** L'API accetta un tetto di spesa alla
   creazione (`budget.max_list_cost`); una sessione che va in loop si ferma da
   sola invece di macinare token per tutto il viaggio.
3. **Rileggi il diff a motore spento.** L'app ti dice cosa Claude ha fatto, non
   ti mostra cosa ha scritto.

Se cambi idea, `scripts/setup-agent.sh` contiene in fondo la configurazione per
richiedere conferma sui comandi shell — ma nota che in quel caso la sessione si
ferma in attesa di un evento `user.tool_confirmation` che questa app non invia:
va aggiunto un comando vocale "conferma" che lo emette.

---

## Limiti noti

- Le sessioni non vengono ripescate al riavvio dell'app: si riparte da una nuova.
- Il repository viene montato ma l'app non mostra né i diff né i file.
- Nessuna gestione dei tool custom (`agent.custom_tool_use`): la sessione si
  fermerebbe in attesa di un risultato che nessuno invia.
- Le anteprime incrementali (`event_delta`) vengono decodificate ma non usate:
  la sintesi parte dal messaggio completo, perché leggere mezza frase e poi
  correggersi suona peggio di aspettare un secondo.
