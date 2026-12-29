// Command peer runs a stdlib-only loopback gRPC peer over cleartext HTTP/2 prior knowledge (h2c)
// and prints one JSON ready line carrying its loopback address.
package main

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
)

const (
	echoPath  = "/leanin.otel.grpc.smoke.Smoke/Echo"
	emptyPath = "/leanin.otel.grpc.smoke.Smoke/Empty"

	grpcContentType         = "application/grpc"
	grpcCodeOK              = 0
	grpcCodeUnimplemented   = 12
	grpcCodeInvalidArgument = 3
)

type readyRecord struct {
	Addr string `json:"addr"`
}

func flushResponse(w http.ResponseWriter) {
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
}

func beginResponse(w http.ResponseWriter) {
	h := w.Header()
	h.Set("Content-Type", grpcContentType)
	w.WriteHeader(http.StatusOK)
	flushResponse(w)
}

func writeMessage(w http.ResponseWriter, payload []byte) error {
	frame := make([]byte, 5+len(payload))
	binary.BigEndian.PutUint32(frame[1:5], uint32(len(payload)))
	copy(frame[5:], payload)
	if _, err := w.Write(frame); err != nil {
		return err
	}
	flushResponse(w)
	return nil
}

func writeTerminal(w http.ResponseWriter, code int, message string) {
	h := w.Header()
	h[http.TrailerPrefix+"grpc-status"] = []string{fmt.Sprintf("%d", code)}
	if message != "" {
		h[http.TrailerPrefix+"grpc-message"] = []string{message}
	}
}

func readMessage(r io.Reader) ([]byte, error) {
	var hdr [5]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return nil, err
	}
	if hdr[0] != 0 {
		return nil, fmt.Errorf("compressed gRPC messages are not supported")
	}
	length := binary.BigEndian.Uint32(hdr[1:5])
	payload := make([]byte, length)
	if length > 0 {
		if _, err := io.ReadFull(r, payload); err != nil {
			return nil, err
		}
	}
	return payload, nil
}

func readUnaryRequest(r io.Reader) ([]byte, error) {
	payload, err := readMessage(r)
	if err != nil {
		return nil, fmt.Errorf("unary request has no message: %w", err)
	}
	if _, err := readMessage(r); err != io.EOF {
		if err == nil {
			return nil, fmt.Errorf("unary request has more than one message")
		}
		return nil, err
	}
	return payload, nil
}

func handle(w http.ResponseWriter, r *http.Request) {
	if r.ProtoMajor != 2 {
		http.Error(w, "gRPC peer requires HTTP/2", http.StatusHTTPVersionNotSupported)
		return
	}
	if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/grpc") {
		http.Error(w, "gRPC peer requires application/grpc", http.StatusUnsupportedMediaType)
		return
	}
	payload, err := readUnaryRequest(r.Body)
	if err != nil {
		beginResponse(w)
		writeTerminal(w, grpcCodeInvalidArgument, err.Error())
		return
	}
	switch r.URL.Path {
	case echoPath:
		beginResponse(w)
		if err := writeMessage(w, payload); err != nil {
			return
		}
		writeTerminal(w, grpcCodeOK, "")
	case emptyPath:
		beginResponse(w)
		if err := writeMessage(w, []byte{}); err != nil {
			return
		}
		writeTerminal(w, grpcCodeOK, "")
	default:
		beginResponse(w)
		writeTerminal(w, grpcCodeUnimplemented, fmt.Sprintf("unknown method %q", r.URL.Path))
	}
}

func main() {
	log.SetOutput(os.Stderr)
	log.SetFlags(0)

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatalf("peer: listen: %v", err)
	}
	protocols := new(http.Protocols)
	protocols.SetUnencryptedHTTP2(true)
	srv := &http.Server{
		Handler:   http.HandlerFunc(handle),
		Protocols: protocols,
	}

	serveErr := make(chan error, 1)
	go func() {
		serveErr <- srv.Serve(ln)
	}()

	line, err := json.Marshal(readyRecord{Addr: ln.Addr().String()})
	if err != nil {
		_ = srv.Close()
		log.Fatalf("peer: encode ready record: %v", err)
	}
	if _, err := fmt.Fprintln(os.Stdout, string(line)); err != nil {
		_ = srv.Close()
		log.Fatalf("peer: write ready record: %v", err)
	}

	stdinDone := make(chan struct{})
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		close(stdinDone)
	}()

	select {
	case <-stdinDone:
		_ = srv.Close()
	case err := <-serveErr:
		if err != nil && err != http.ErrServerClosed {
			log.Printf("peer: serve: %v", err)
		}
	}
}
