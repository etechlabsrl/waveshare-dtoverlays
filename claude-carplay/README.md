# Claude in auto — CarPlay + voce

App iOS per parlare con un agent Claude mentre guidi: detti la richiesta, la
sintesi vocale ti legge la risposta, e il ciclo riparte da solo senza toccare
niente.

---

## Leggi prima questo

Tre cose che cambiano cosa puoi farci davvero.

### 1. CarPlay richiede un'autorizzazione di Apple — ma esiste la categoria giusta

CarPlay non accetta app arbitrarie: la scena si attiva solo con un *entitlement*
che Apple approva caso per caso, e l'app deve rientrare in una categoria
supportata.

Fino a poco fa un assistente vocale non rientrava in nessuna. **Non è più così.**
Il CarPlay Developer Guide di giugno 2026 elenca la categoria *voice-based
conversational apps*, con entitlement
`com.apple.developer.carplay-voice-based-conversation` e minimo **iOS 26.4**.
È esattamente questa app: nessuna forzatura, nessuna categoria da interpretare.

Cosa significa in pratica:

| Contesto | Schermo CarPlay | Voce |
| --- | --- | --- |
| Simulatore CarPlay | funziona | funziona |
| Device, entitlement approvato | funziona | funziona |
| Device, senza entitlement | **non si connette** | funziona lo stesso |

L'ultima riga resta il punto importante: **il loop vocale non dipende da
CarPlay**. Senza entitlement l'app è un'app iPhone normale, l'audio esce dalle
casse via Bluetooth o cavo, e la usi a voce identicamente — solo, non vedi nulla
sul cruscotto. Puoi svilupparla e usarla mentre la richiesta è in coda.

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

## Ottenere l'entitlement

Si richiede da <https://developer.apple.com/contact/carplay/>, scegliendo la
categoria *voice-based conversational app*. Apple valuta ogni richiesta; una
volta approvata, il provisioning profile accetta la chiave e l'icona compare
sulla home di CarPlay.

Attenzione a una conseguenza che il guide dichiara esplicitamente: non puoi
mostrare CarPlay solo ad alcuni utenti. **Pubblica con CarPlay attivo solo
quando sei pronto che lo veda chiunque.**

### I tre requisiti della categoria

Sono testuali, dal CarPlay Developer Guide (giugno 2026), e questo è come il
codice li rispetta:

| Requisito Apple | Dove è implementato |
| --- | --- |
| *"Primary modality of voice upon launch"* — e dopo il lancio, rispondere a domande o richieste ed eseguire azioni | `CarPlaySceneDelegate.templateApplicationScene(_:didConnect:)` chiama `loop.begin()` sulla connessione: nessun tap richiesto |
| *"Only hold an audio session open when voice features are actively being used"* | `AudioSessionManager.activateForVoice()` è chiamato per turno, non al lancio; `goIdle()` rilascia la sessione, e dopo tre turni senza parlato il loop si ferma da solo |
| *"Optimize for voice interaction (don't show text or imagery in response to queries)"* | Lo schermo CarPlay mostra solo lo stato ("Claude sta parlando"), mai la risposta. La trascrizione vive sul telefono |

### Due vincoli tecnici che ne discendono

**La registrazione è legata al voice control template.** In CarPlay registrare
di norma non è permesso; l'eccezione per le app conversazionali è condizionata:
*"recording features may be used, but only in conjunction with the voice control
template"*. Nel codice i due sono tenuti in lockstep — ogni stato diverso da
`.idle` apre il microfono **e** presenta il template, e `begin()` cambia stato
prima di attivare l'audio proprio per rispettare quest'ordine. Se tocchi
`syncVoiceTemplate(for:)` o l'ordine dentro `begin()`, stai toccando un
requisito di approvazione, non un dettaglio di UI.

**Profondità massima 3 template.** Le app conversazionali sono limitate a 3
(radice inclusa). Qui siamo a 2: lista radice + modale vocale. I template
ammessi per la categoria sono action sheet, alert, grid, list, tab bar e voice
control (quest'ultimo da iOS 26.4). Usarne uno non ammesso solleva un'eccezione
a runtime, non un warning.

### Cosa manca ancora

- **Icona e asset CarPlay**: il progetto non ne ha. Servono prima della review.
- **Il target è iOS 26.4**, imposto dall'entitlement: tagli fuori i device più
  vecchi, ed è una scelta obbligata, non un'ottimizzazione.
- **Due action button** sul voice control template sono ammessi da iOS 26.4
  (più i pulsanti della navigation bar). Non li ho implementati perché non ho
  potuto verificare la firma esatta dell'API, e inventarla avrebbe prodotto
  codice che non compila.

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
dispositivo con `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. Quell'attributo
non è un dettaglio: CarPlay si usa quasi sempre a iPhone bloccato, e il guide
elenca `kSecAttrAccessibleWhenUnlocked`, `…WhenUnlockedThisDeviceOnly` e
`…WhenPasscodeSetThisDeviceOnly` come illeggibili in quello stato. Con uno di
quelli l'app funzionerebbe alla scrivania e fallirebbe in auto.

### Prima build: togli l'entitlement

**La firma fallisce finché Apple non approva la richiesta.** Il guide è
esplicito: *"Xcode and Simulator require a Provisioning Profile that supports
CarPlay"* — vale anche per il simulatore, non solo per il device. Con la chiave
CarPlay in `ClaudeCarPlay.entitlements` e nessun profilo che la contenga, non
compili nulla.

Quindi il primo giorno si lavora così: commenta la chiave nell'entitlements e
compila. Perdi lo schermo del cruscotto, non il resto — il loop vocale, la
sessione, la sintesi e la dettatura funzionano tutti sull'app iPhone, che è
l'80% di ciò che c'è da far funzionare. Rimetti la chiave quando il profilo
aggiornato arriva.

In parallelo manda la richiesta: l'approvazione non è immediata e non c'è
motivo di aspettare di aver finito il codice per inviarla. Serve un account
Apple Developer Program attivo (99 €/anno) — le richieste di entitlement non
sono disponibili con un account gratuito.

Per provare la scena CarPlay senza hardware, una volta approvato: Xcode →
Simulatore → I/O → External Displays → CarPlay. Esiste anche CarPlay Simulator,
un'app Mac separata inclusa negli Additional Tools for Xcode.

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

Il prezzo è reale: in Bluetooth la sessione con registrazione attiva blocca
l'auto sul profilo hands-free, e la voce sintetizzata suona come una telefonata
invece che come musica. Dura solo quanto il turno — la sessione viene rilasciata
appena il loop torna a riposo, come il guide richiede — quindi la radio riparte
tra una domanda e l'altra. Su CarPlay via cavo il problema non si pone. Se
preferisci la qualità audio, disattiva "Interrompi a voce mentre parla" nelle
impostazioni.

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
