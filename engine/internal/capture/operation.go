package capture

import (
	"bytes"
	"encoding/json"
	"io"
	"mime"
	"mime/multipart"
	"net/url"
	"slices"
	"strings"

	"tapira/internal/content"
)

// GraphQL and JSON-RPC send everything to one address, and only the body tells
// one request from another. So the writer reads what is asked for out of it,
// behind the traffic.

const (
	headLimit = 64 << 10 // how much of a request is read for its operation
	headTries = 8        // how often, while more of it may follow
	opLimit   = 200
)

// learn collects the start of the request. Only the writer calls it.
func (t *Tx) learn(p []byte) {
	if t.learnt {
		t.follow(p)
		return
	}
	if t.head == nil && !t.readable(p) {
		if t.starts = t.newStarts(); t.starts != nil {
			t.learnt = true
			t.follow(p)
			return
		}
		t.conclude()
		return
	}
	t.head = append(t.head, p[:min(len(p), headLimit-len(t.head))]...)
	if len(t.head) == headLimit {
		t.conclude()
		return
	}
	end := bytes.TrimRight(t.head, " \t\r\n")
	if len(end) > 0 && strings.IndexByte("}]", end[len(end)-1]) >= 0 && t.tries < headTries {
		if t.tries++; json.Valid(t.head) {
			t.conclude()
		}
	}
}

// readable tells by the first piece whether there can be an operation in it.
func (t *Tx) readable(p []byte) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.r.Kind != "http" {
		return false
	}
	if p = bytes.TrimLeft(p, " \t\r\n"); len(p) > 0 && (p[0] == '{' || p[0] == '[') {
		return true
	}
	typ := strings.ToLower(HeaderValue(t.r.ReqHeader, "Content-Type"))
	return strings.Contains(typ, "graphql") || strings.HasPrefix(typ, "multipart/form-data") ||
		strings.Contains(typ, "json") && HeaderValue(t.r.ReqHeader, "Content-Encoding") != ""
}

// conclude notes the operation once no more of the request is needed.
func (t *Tx) conclude() {
	if t.learnt {
		t.follow(nil)
		return
	}
	t.mu.Lock()
	header, address, plain := t.r.ReqHeader, t.r.URL, t.r.Req.Plain
	t.mu.Unlock()
	head := t.head
	t.head, t.learnt = nil, true
	if enc := strings.ToLower(HeaderValue(header, "Content-Encoding")); enc != "" && enc != "identity" && !plain {
		if r := content.Decoder(enc, bytes.NewReader(head)); r != nil {
			head, _ = io.ReadAll(io.LimitReader(r, headLimit)) // what there is of it
		}
	}
	op, typ := "", HeaderValue(header, "Content-Type")
	if strings.Contains(strings.ToLower(typ), "application/graphql") && !bytes.HasPrefix(bytes.TrimSpace(head), []byte(`{"`)) {
		op = graphQL(string(head), "")
	} else if strings.HasPrefix(strings.ToLower(typ), "multipart/form-data") {
		op = operationInForm(typ, head)
	} else if len(head) > 0 {
		op = operationsIn(head)
	}
	if op == "" {
		op = operationInURL(address)
	}
	if op == "" {
		return
	}
	t.mu.Lock()
	t.r.Op = shorten(op)
	t.mu.Unlock()
	t.s.version.Add(1)
}

// operationInURL finds the operation of a GraphQL query that is sent with GET.
func operationInURL(address string) string {
	_, query, _ := strings.Cut(address, "?")
	if !strings.Contains(query, "query=") && !strings.Contains(query, "operationName=") {
		return ""
	}
	v, _ := url.ParseQuery(query) // with whatever can be read
	c := call{query: v.Get("query"), name: v.Get("operationName")}
	c.known = v.Has("variables") || v.Has("extensions")
	return c.String()
}

// operationInForm finds the operations of a GraphQL request that uploads files.
// They come before the files, which are not read. The end may be missing.
func operationInForm(contentType string, body []byte) string {
	_, param, err := mime.ParseMediaType(contentType)
	if err != nil || param["boundary"] == "" {
		return ""
	}
	form := multipart.NewReader(bytes.NewReader(body), param["boundary"])
	for {
		part, err := form.NextPart()
		if err != nil {
			return ""
		}
		if part.FormName() == "operations" {
			text, _ := io.ReadAll(part) // with whatever there is of it
			return operationsIn(text)
		}
	}
}

// call is one object in the body of a request.
type call struct {
	query, name string
	known       bool // has something that goes along with the name of a GraphQL operation
	rpc         bool
	method      string
}

func (c call) String() string {
	if c.rpc {
		return c.method
	}
	if op := graphQL(c.query, c.name); op != "" {
		return op
	}
	if c.known {
		return c.name // the server knows the query already
	}
	return ""
}

// operationsIn reads one call or a list of them. The end may be missing.
func operationsIn(body []byte) string {
	d := json.NewDecoder(bytes.NewReader(body))
	first, err := d.Token()
	if err != nil {
		return ""
	}
	if first == json.Delim('{') {
		return readCall(d).String()
	}
	if first != json.Delim('[') {
		return ""
	}
	var all []string
	for {
		if next, err := d.Token(); err != nil || next != json.Delim('{') {
			return strings.Join(all, ", ")
		}
		if op := readCall(d).String(); op != "" && !slices.Contains(all, op) {
			all = append(all, op)
		}
	}
}

// readCall reads an object whose bracket has been read, as far as it goes.
func readCall(d *json.Decoder) (c call) {
	for {
		key, err := d.Token()
		if err != nil || key == json.Delim('}') {
			return c
		}
		value, err := d.Token()
		if err != nil {
			c.known = c.known || key == "query" // too long to be read
			return c
		}
		text, _ := value.(string)
		switch key {
		case "query":
			c.query = text
		case "operationName":
			c.name = text
		case "variables", "extensions", "id", "documentId":
			c.known = true
		case "jsonrpc":
			c.rpc = true
		case "method":
			c.method = text
		}
		if bracket, ok := value.(json.Delim); ok && (bracket == '{' || bracket == '[') {
			for depth := 1; depth > 0; {
				next, err := d.Token()
				if err != nil {
					return c
				}
				switch next {
				case json.Delim('{'), json.Delim('['):
					depth++
				case json.Delim('}'), json.Delim(']'):
					depth--
				}
			}
		}
	}
}

// graphQL names the operation of a document, such as "mutation Login". One
// without a name is told by the fields it asks for, as in "query { user }".
// Of several, name picks one. It returns "" if the text is not GraphQL.
func graphQL(doc, name string) string {
	next := words(doc)
	word := next()
	for word != "" {
		kind, title := word, ""
		switch word {
		case "{":
			kind = "query"
		case "query", "mutation", "subscription", "fragment":
			if word = next(); word != "{" && word != "(" && word != "@" {
				title = word
			}
		default:
			return ""
		}
		// Variables and directives come before the fields, and may have
		// brackets of their own.
		for round := 0; word != "" && (word != "{" || round > 0); word = next() {
			switch word {
			case "(":
				round++
			case ")":
				round--
			}
		}
		if word == "" {
			return "" // just some words
		}
		fields := rootFields(next)
		if kind != "fragment" && (name == "" || name == title) {
			if title != "" {
				return kind + " " + title
			}
			if len(fields) == 0 {
				return ""
			}
			return kind + " { " + strings.Join(fields, " ") + " }"
		}
		word = next()
	}
	return ""
}

// rootFields reads up to the bracket that ends the fields.
func rootFields(next func() string) (fields []string) {
	round, last := 0, ""
	for depth := 1; depth > 0; {
		word := next()
		switch word {
		case "":
			return fields
		case "(":
			round++
		case ")":
			round--
		case "{":
			depth++
		case "}":
			depth--
		case ":", "@", "...":
		default:
			if depth != 1 || round > 0 || last == "@" || last == "..." || last == "... on" {
				break
			}
			if last == ":" && len(fields) > 0 {
				fields[len(fields)-1] = word // what came before was an alias
			} else if len(fields) < 4 {
				fields = append(fields, word)
			}
		}
		if last == "..." && word == "on" {
			word = "... on"
		}
		last = word
	}
	return fields
}

// words returns the names and marks of a GraphQL document one by one, without
// comments and the content of strings, and "" at the end.
func words(doc string) func() string {
	name := func(c byte) bool {
		return c == '_' || '0' <= c && c <= '9' || 'a' <= c && c <= 'z' || 'A' <= c && c <= 'Z'
	}
	return func() string {
		for len(doc) > 0 {
			c := doc[0]
			switch {
			case strings.IndexByte(" \t\r\n,", c) >= 0:
				doc = doc[1:]
			case strings.HasPrefix(doc, "\ufeff"):
				doc = doc[3:]
			case c == '#':
				_, doc, _ = strings.Cut(doc, "\n")
			case strings.HasPrefix(doc, `"""`):
				_, doc, _ = strings.Cut(doc[3:], `"""`)
				return `"`
			case c == '"':
				i := 1
				for i < len(doc) && doc[i] != '"' {
					if doc[i] == '\\' {
						i++
					}
					i++
				}
				doc = doc[min(i+1, len(doc)):]
				return `"`
			case strings.HasPrefix(doc, "..."):
				doc = doc[3:]
				return "..."
			case name(c):
				i := 1
				for i < len(doc) && name(doc[i]) {
					i++
				}
				word := doc[:i]
				doc = doc[i:]
				return word
			default:
				word := doc[:1]
				doc = doc[1:]
				return word
			}
		}
		return ""
	}
}
