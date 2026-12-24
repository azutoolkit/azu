// server [CERTIFICATE KEY]; GOMAXPROCS=n threads. Prints its port.
package main

import (
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
)

var chunk = make([]byte, 65536)
var names, values [30]string

func main() {
	for i := range chunk {
		chunk[i] = 'x'
	}
	for i := range names {
		names[i], values[i] = fmt.Sprintf("X-Field-%d", i), fmt.Sprintf("value %d", i)
	}
	h := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/bytes":
			n, _ := strconv.Atoi(r.URL.Query().Get("n"))
			w.Header().Set("Content-Length", strconv.Itoa(n))
			for n > 0 {
				k := min(n, len(chunk))
				if _, err := w.Write(chunk[:k]); err != nil {
					return
				}
				n -= k
			}
		case "/upload":
			io.Copy(io.Discard, r.Body)
		case "/headers":
			for i := range names {
				w.Header().Set(names[i], values[i])
			}
			io.WriteString(w, "ok")
		default:
			w.Header().Set("Content-Type", "text/plain")
			io.WriteString(w, "Hello, World!")
		}
	})
	p := new(http.Protocols)
	p.SetHTTP1(true)
	p.SetHTTP2(true)
	p.SetUnencryptedHTTP2(true)
	s := &http.Server{Handler: h, Protocols: p}
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	fmt.Println(l.Addr().(*net.TCPAddr).Port)
	if len(os.Args) > 2 {
		panic(s.ServeTLS(l, os.Args[1], os.Args[2]))
	}
	panic(s.Serve(l))
}
