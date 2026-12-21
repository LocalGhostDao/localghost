package shadow

import (
	"encoding/json"
	"strconv"
	"strings"
)

// WHAT IS DELETED IS GONE FROM HERE TOO. The records in this package quote: a cold read keeps the
// question, a named conduct keeps the box's sentence, a month's observation keeps the person's own
// sentences, and the notification that carried it keeps them again. Until 21 December 2026
// deleting a chat, a mail or a voice note left all of that standing (audit run 3): the words were
// off the screen they were deleted from and still in the database, in SHADOW and in the
// notifications.
//
// Forget is called by ghost.secd BEFORE the thing itself is deleted, because the words to look
// for are read from it. Sweep is ghost.shadowd's, at every pass: it clears what was left behind
// before this existed, and what a read that was under way when its chat was deleted wrote after.
//
// An observation about the one thing goes whole. One about a month, made of sentences from many
// places, loses the sentences that came from it and keeps its count: that so many were written
// stays true, and what they said does not stay.

// withdrawn stands in a body where a quoted sentence was.
const withdrawn = "(deleted)"

// flat puts words on one line, single spaces: how a quoted sentence is compared with its source.
func flat(s string) string { return strings.Join(strings.Fields(s), " ") }

// Forget removes everything recorded here about a chat ("chat:12"), a mail ("mail:7") or a voice
// note ("voice:<id>").
func Forget(db DB, ref string) error {
	kind, id, ok := strings.Cut(ref, ":")
	if !ok || id == "" {
		return nil
	}
	var texts []string
	read := func(q string, args ...any) error {
		rows, err := db.Query(q, args...)
		if err != nil {
			return err
		}
		for _, v := range rows.Vals {
			if len(v) > 0 && v[0] != nil && strings.TrimSpace(*v[0]) != "" {
				texts = append(texts, flat(*v[0]))
			}
		}
		return nil
	}
	switch kind {
	case "chat":
		n, err := strconv.ParseInt(id, 10, 64)
		if err != nil {
			return nil
		}
		if err := read("SELECT content FROM chat_messages WHERE chat_id = $1", n); err != nil {
			return err
		}
		if err := db.Exec("DELETE FROM shadow_reads WHERE chat_id = $1", n); err != nil {
			return err
		}
		if err := db.Exec("DELETE FROM notifications WHERE service = $1 AND link = $2", service, "shadow:"+ref); err != nil {
			return err
		}
	case "mail":
		// ghost.noted's own "mail from ... about ..." too: a deleted mail's subject stayed in
		// the notifications for up to a week
		if err := db.Exec("DELETE FROM notifications WHERE link = $1", ref); err != nil {
			return err
		}
	case "voice":
		if err := read("SELECT body FROM journal_entries WHERE source = 'ghost.voiced' AND ref = $1", ref); err != nil {
			return err
		}
	default:
		return nil
	}
	if err := db.Exec("DELETE FROM shadow_observations WHERE subject = $1 OR subject LIKE $2", ref, likeEscape(ref)+"/%"); err != nil {
		return err
	}
	return withdraw(db, func(where string) bool { return where == ref }, texts)
}

// Sweep removes what is recorded about chats and mails that are no longer there.
func Sweep(db DB) error {
	for _, q := range []string{
		"DELETE FROM shadow_reads r WHERE NOT EXISTS (SELECT 1 FROM chats c WHERE c.id = r.chat_id)",
		`DELETE FROM shadow_observations o WHERE o.subject ~ '^chat:[0-9]+(/|$)'
			AND NOT EXISTS (SELECT 1 FROM chats c WHERE c.id::text = substring(o.subject from '^chat:([0-9]+)'))`,
		`DELETE FROM shadow_observations o WHERE o.subject ~ '^mail:[0-9]+$'
			AND NOT EXISTS (SELECT 1 FROM mail_messages m WHERE m.id::text = substring(o.subject from '^mail:([0-9]+)$'))`,
	} {
		if err := db.Exec(q); err != nil {
			return err
		}
	}
	if err := db.Exec(`DELETE FROM notifications n WHERE n.service = $1 AND n.link ~ '^shadow:chat:[0-9]+$'
		AND NOT EXISTS (SELECT 1 FROM chats c WHERE c.id::text = substring(n.link from '^shadow:chat:([0-9]+)$'))`, service); err != nil {
		return err
	}
	rows, err := db.Query("SELECT id FROM chats")
	if err != nil {
		return err
	}
	live := make(map[string]bool, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) > 0 {
			live["chat:"+deref(v[0])] = true
		}
	}
	return withdraw(db, func(where string) bool { return strings.HasPrefix(where, "chat:") && !live[where] }, nil)
}

// withdraw takes sentences out of the observations made over a month: the ones whose place is
// gone, and the ones found word for word in texts (a voice note's sentences are not kept with
// the note's id, and the box's own opening line is kept with no place at all).
func withdraw(db DB, gone func(where string) bool, texts []string) error {
	rows, err := db.Query("SELECT id, body, data FROM shadow_observations WHERE subject LIKE 'month:%'")
	if err != nil {
		return err
	}
	from := func(s string) bool {
		if s = strings.TrimSuffix(flat(s), "…"); s == "" {
			return false
		}
		for _, t := range texts {
			if strings.Contains(t, s) {
				return true
			}
		}
		return false
	}
	for i, v := range rows.Vals {
		if len(v) < 3 {
			continue
		}
		body, data, words := withdrawFrom(deref(v[1]), deref(v[2]), gone, from)
		if len(words) == 0 {
			continue
		}
		if err := db.Exec("UPDATE shadow_observations SET body = $2, data = $3 WHERE id = $1", int64At(rows.Vals, i, 0), body, data); err != nil {
			return err
		}
		for _, w := range words {
			if err := db.Exec("UPDATE notifications SET body = replace(body, $2, $3) WHERE service = $1 AND position($2 in body) > 0", service, w, withdrawn); err != nil {
				return err
			}
		}
	}
	return nil
}

// withdrawFrom is withdraw on one observation (pure, for the tests): its body and data without
// the sentences that are gone, and those sentences.
func withdrawFrom(body, data string, gone func(where string) bool, from func(text string) bool) (string, string, []string) {
	var d map[string]any
	if json.Unmarshal([]byte(data), &d) != nil {
		return body, data, nil
	}
	var words []string
	text := func(m map[string]any, k string) string { s, _ := m[k].(string); return s }
	if list, ok := d["sentences"].([]any); ok {
		keep := []any{}
		for _, x := range list {
			m, _ := x.(map[string]any)
			if m != nil && (gone(text(m, "where")) || from(text(m, "text"))) {
				words = append(words, text(m, "text"))
				continue
			}
			keep = append(keep, x)
		}
		d["sentences"] = keep
	}
	if list, ok := d["otherSide"].([]any); ok {
		keep := []any{}
		for _, x := range list {
			m, _ := x.(map[string]any)
			chat, _ := m["chat"].(float64)
			if m != nil && gone("chat:"+strconv.FormatInt(int64(chat), 10)) {
				words = append(words, text(m, "question"), text(m, "cold"))
				continue
			}
			keep = append(keep, x)
		}
		d["otherSide"] = keep
	}
	if ex := text(d, "example"); ex != "" && from(ex) {
		words = append(words, ex)
		d["example"] = ""
	}
	out := words[:0]
	for _, w := range words {
		if w != "" {
			body = strings.ReplaceAll(body, w, withdrawn)
			out = append(out, w)
		}
	}
	if len(out) == 0 {
		return body, data, nil
	}
	b, err := json.Marshal(d)
	if err != nil {
		return body, data, nil
	}
	return body, string(b), out
}
