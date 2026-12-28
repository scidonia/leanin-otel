// Command otlp-peer runs a stdlib-only loopback gRPC peer over cleartext HTTP/2 prior knowledge
// (h2c) serving the OTLP trace, log and metric Export paths and a control RPC.
package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"flag"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	tracePath   = "/opentelemetry.proto.collector.trace.v1.TraceService/Export"
	logsPath    = "/opentelemetry.proto.collector.logs.v1.LogsService/Export"
	metricsPath = "/opentelemetry.proto.collector.metrics.v1.MetricsService/Export"
	controlPath = "/leanin.otel.grpc.smoke.OtlpControl/State"

	grpcContentType = "application/grpc"
)

type readyRecord struct {
	Addr   string `json:"addr"`
	Scheme string `json:"scheme"`
	CA     string `json:"ca"`
}

type requestRecord struct {
	Path       string            `json:"path"`
	PayloadHex string            `json:"payloadHex"`
	Metadata   map[string]string `json:"metadata"`
	WireValid  bool              `json:"wireValid"`
}

type controlResponse struct {
	Connections      int             `json:"connections"`
	TotalConnections uint64          `json:"totalConnections"`
	Streams          int             `json:"streams"`
	Requests         []requestRecord `json:"requests"`
}

type peerState struct {
	mu      sync.Mutex
	otlp    map[uint64]bool
	streams int
	records []requestRecord
}

type trackedConn struct {
	net.Conn
	id uint64
}

type countingListener struct {
	net.Listener
	total  atomic.Uint64
	nextID atomic.Uint64
}

func (l *countingListener) Accept() (net.Conn, error) {
	conn, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}
	l.total.Add(1)
	id := l.nextID.Add(1)
	return &trackedConn{Conn: conn, id: id}, nil
}

type connIDKey struct{}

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

func readVarint(b []byte) (uint64, int, bool) {
	var x uint64
	for i := 0; i < len(b) && i < 10; i++ {
		c := b[i]
		if i == 9 && c > 1 {
			return 0, 0, false
		}
		x |= uint64(c&0x7f) << (7 * uint(i))
		if c < 0x80 {
			return x, i + 1, true
		}
	}
	return 0, 0, false
}

// validProto reports whether b is a syntactically valid protobuf message at the top level.
func validProto(b []byte) bool {
	i := 0
	for i < len(b) {
		tag, n, ok := readVarint(b[i:])
		if !ok || tag == 0 {
			return false
		}
		i += n
		field := tag >> 3
		wire := tag & 7
		if field == 0 {
			return false
		}
		switch wire {
		case 0:
			_, n, ok := readVarint(b[i:])
			if !ok {
				return false
			}
			i += n
		case 1:
			if len(b)-i < 8 {
				return false
			}
			i += 8
		case 2:
			length, n, ok := readVarint(b[i:])
			if !ok {
				return false
			}
			i += n
			if length > uint64(len(b)-i) {
				return false
			}
			i += int(length)
		case 5:
			if len(b)-i < 4 {
				return false
			}
			i += 4
		default:
			return false
		}
	}
	return true
}

func metadataOf(r *http.Request) map[string]string {
	metadata := make(map[string]string)
	for name, values := range r.Header {
		metadata[strings.ToLower(name)] = strings.Join(values, ",")
	}
	return metadata
}

func (s *peerState) record(connID uint64, r *http.Request, payload []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.otlp[connID] = true
	s.streams++
	s.records = append(s.records, requestRecord{
		Path:       r.URL.Path,
		PayloadHex: hex.EncodeToString(payload),
		Metadata:   metadataOf(r),
		WireValid:  validProto(payload),
	})
}

func (s *peerState) snapshot(total uint64) controlResponse {
	s.mu.Lock()
	defer s.mu.Unlock()
	records := make([]requestRecord, len(s.records))
	copy(records, s.records)
	return controlResponse{
		Connections:      len(s.otlp),
		TotalConnections: total,
		Streams:          s.streams,
		Requests:         records,
	}
}

func generateCertificates(dir string) (string, tls.Certificate, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", tls.Certificate{}, err
	}
	now := time.Now()
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return "", tls.Certificate{}, err
	}
	caTemplate := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "leanin-otel-grpc test CA"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.Add(24 * time.Hour),
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature,
		BasicConstraintsValid: true,
		IsCA:                  true,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, caTemplate, caTemplate, &caKey.PublicKey, caKey)
	if err != nil {
		return "", tls.Certificate{}, err
	}
	leafKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return "", tls.Certificate{}, err
	}
	leafTemplate := &x509.Certificate{
		SerialNumber: big.NewInt(2),
		Subject:      pkix.Name{CommonName: "leanin-otel-grpc peer"},
		NotBefore:    now.Add(-time.Hour),
		NotAfter:     now.Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		DNSNames:     []string{"localhost"},
	}
	leafDER, err := x509.CreateCertificate(rand.Reader, leafTemplate, caTemplate, &leafKey.PublicKey, caKey)
	if err != nil {
		return "", tls.Certificate{}, err
	}
	keyDER, err := x509.MarshalECPrivateKey(leafKey)
	if err != nil {
		return "", tls.Certificate{}, err
	}
	caPath := filepath.Join(dir, "ca.pem")
	leafPath := filepath.Join(dir, "leaf.pem")
	keyPath := filepath.Join(dir, "leaf-key.pem")
	writePEM := func(path, kind string, der []byte) error {
		data := pem.EncodeToMemory(&pem.Block{Type: kind, Bytes: der})
		return os.WriteFile(path, data, 0o600)
	}
	if err := writePEM(caPath, "CERTIFICATE", caDER); err != nil {
		return "", tls.Certificate{}, err
	}
	if err := writePEM(leafPath, "CERTIFICATE", leafDER); err != nil {
		return "", tls.Certificate{}, err
	}
	if err := writePEM(keyPath, "EC PRIVATE KEY", keyDER); err != nil {
		return "", tls.Certificate{}, err
	}
	cert := tls.Certificate{Certificate: [][]byte{leafDER}, PrivateKey: leafKey}
	return caPath, cert, nil
}

func main() {
	log.SetOutput(os.Stderr)
	log.SetFlags(0)
	useTLS := flag.Bool("tls", false, "serve gRPC over TLS")
	certDir := flag.String("cert-dir", "", "directory for generated TLS certificate files")
	flag.Parse()

	var (
		caPath   string
		tlsCert  *tls.Certificate
	)
	if *useTLS {
		dir := *certDir
		if dir == "" {
			tempDir, err := os.MkdirTemp("", "otlp-peer-certs-")
			if err != nil {
				log.Fatalf("otlp-peer: create cert dir: %v", err)
			}
			dir = tempDir
		}
		ca, cert, err := generateCertificates(dir)
		if err != nil {
			log.Fatalf("otlp-peer: generate certificates: %v", err)
		}
		caPath = ca
		tlsCert = &cert
	}

	state := &peerState{otlp: make(map[uint64]bool)}
	base, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatalf("otlp-peer: listen: %v", err)
	}
	ln := &countingListener{Listener: base}

	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
			writeTerminal(w, 3, err.Error())
			return
		}
		if r.URL.Path == controlPath {
			body, err := json.Marshal(state.snapshot(ln.total.Load()))
			if err != nil {
				beginResponse(w)
				writeTerminal(w, 13, err.Error())
				return
			}
			beginResponse(w)
			if err := writeMessage(w, body); err != nil {
				return
			}
			writeTerminal(w, 0, "")
			return
		}
		switch r.URL.Path {
		case tracePath, logsPath, metricsPath:
		default:
			beginResponse(w)
			writeTerminal(w, 12, fmt.Sprintf("unknown method %q", r.URL.Path))
			return
		}
		connID, _ := r.Context().Value(connIDKey{}).(uint64)
		state.record(connID, r, payload)
		mode := r.Header.Get("x-smoke-mode")
		switch mode {
		case "empty-response":
			beginResponse(w)
			if err := writeMessage(w, []byte{}); err != nil {
				return
			}
			writeTerminal(w, 0, "")
		case "no-message":
			beginResponse(w)
			writeTerminal(w, 0, "")
		case "unavailable":
			beginResponse(w)
			writeTerminal(w, 14, "peer unavailable")
		case "invalid-argument":
			beginResponse(w)
			writeTerminal(w, 3, "peer invalid argument")
		case "cancelled":
			beginResponse(w)
			writeTerminal(w, 1, "call cancelled")
		case "slow-deadline":
			select {
			case <-time.After(2 * time.Second):
			case <-r.Context().Done():
				return
			}
			beginResponse(w)
			if err := writeMessage(w, payload); err != nil {
				return
			}
			writeTerminal(w, 0, "")
		default:
			beginResponse(w)
			if err := writeMessage(w, payload); err != nil {
				return
			}
			writeTerminal(w, 0, "")
		}
	})

	protocols := new(http.Protocols)
	if *useTLS {
		protocols.SetHTTP1(false)
		protocols.SetHTTP2(true)
	} else {
		protocols.SetUnencryptedHTTP2(true)
	}
	srv := &http.Server{
		Handler: handler,
		Protocols: protocols,
		ConnContext: func(ctx context.Context, c net.Conn) context.Context {
			if tracked, ok := c.(*trackedConn); ok {
				return context.WithValue(ctx, connIDKey{}, tracked.id)
			}
			return ctx
		},
	}
	if *useTLS {
		srv.TLSConfig = &tls.Config{
			Certificates: []tls.Certificate{*tlsCert},
			NextProtos:   []string{"h2"},
			MinVersion:   tls.VersionTLS12,
		}
	}

	serveErr := make(chan error, 1)
	go func() {
		if *useTLS {
			serveErr <- srv.ServeTLS(ln, "", "")
		} else {
			serveErr <- srv.Serve(ln)
		}
	}()

	scheme := "http"
	if *useTLS {
		scheme = "https"
	}
	line, err := json.Marshal(readyRecord{
		Addr:   ln.Addr().String(),
		Scheme: scheme,
		CA:     caPath,
	})
	if err != nil {
		_ = srv.Close()
		log.Fatalf("otlp-peer: encode ready record: %v", err)
	}
	if _, err := fmt.Fprintln(os.Stdout, string(line)); err != nil {
		_ = srv.Close()
		log.Fatalf("otlp-peer: write ready record: %v", err)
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
			log.Printf("otlp-peer: serve: %v", err)
		}
	}
}
