# Eros · app della serata del giovedì

Web app per il gioco dei tavoli: match, drink offerti (1 per sé + 4 da ricevere, slot extra e drink a 5 € con SumUp), bottiglie da condividere, foto sul maxischermo, presenze e gadget, schermate per bar, camerieri, maxischermo e admin.

## Struttura
- `web/` sito statico da pubblicare (Vercel, cartella principale `web`)
  - `index.html` app ospite (i QR dei tavoli aprono `/?t=NUMERO`)
  - `staff.html` bar, camerieri, maxischermo, admin, stampa QR tavoli
  - `regolamento.html` regolamento completo
  - `style.css` **tutto lo stile**: colori, caratteri, logo (sezione TEMA)
  - `config.js` indirizzo e chiave pubblica del progetto Supabase
- `supabase/schema.sql` database, regole del gioco e sicurezza (da eseguire nel SQL Editor)
- `supabase/functions/sumup/index.ts` funzione pagamenti SumUp

## Regole principali (tutte controllate sul server)
- Gioco 22:00–00:30 (ultimo invio alle 00:30, alle 00:31 chiude), locale fino alle 02:00
- Un drink offerto ogni 10 minuti; chi riceve ha 5 minuti per accettare; se rifiuta o scade il timer di chi offre si azzera
- 1 drink per sé (al tavolo durante il gioco, al bancone dopo) + 4 da ricevere
- Finiti i 4: slot extra a 5 € (comprati da chi riceve) oppure drink pagato 5 € da chi offre, **solo dopo che è stato accettato**
- Buoni (drink per sé non preso e slot non usati) ritirabili al bancone con QR/codice fino alle 02:00
- Bottiglie: invito a una persona o a un tavolo; dopo l'accettazione si paga in cassa e il bar preme "Pagata, servi"
- Gadget ogni 4 presenze

## Primo admin
Dopo essersi registrata dall'app, nel SQL Editor di Supabase:
```sql
update profiles set role = 'admin' where email = 'LA-TUA-EMAIL';
```
Gli altri ruoli (bar, camerieri, schermo) si assegnano dalla pagina Admin.

## Segreti della funzione SumUp
`SUMUP_API_KEY` (chiave segreta `sup_sk_…`) e `SUMUP_MERCHANT_CODE`.
