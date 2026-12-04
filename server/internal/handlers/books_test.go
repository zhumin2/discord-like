package handlers

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

// 反代给 talebook-go 的 token 必须是它认识的形状：HS256 + sub + exp。
func TestBookTokenShape(t *testing.T) {
	p := &bookProxy{secret: []byte("test-secret")}
	tok := p.token("uid-1", "alice")
	parts := strings.Split(tok, ".")
	if len(parts) != 3 {
		t.Fatalf("token 段数 = %d, want 3", len(parts))
	}
	mac := hmac.New(sha256.New, []byte("test-secret"))
	_, _ = mac.Write([]byte(parts[0] + "." + parts[1]))
	got, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil || !hmac.Equal(got, mac.Sum(nil)) {
		t.Fatalf("签名不正确")
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		t.Fatal(err)
	}
	var c struct {
		Sub  string `json:"sub"`
		Name string `json:"name"`
		Exp  int64  `json:"exp"`
		Iat  int64  `json:"iat"`
	}
	if err := json.Unmarshal(payload, &c); err != nil {
		t.Fatal(err)
	}
	if c.Sub != "uid-1" || c.Name != "alice" {
		t.Fatalf("claims 不对: %+v", c)
	}
	if c.Exp <= time.Now().Unix() {
		t.Fatalf("exp 应大于当前时间: %d", c.Exp)
	}
	if c.Exp-time.Now().Unix() > int64(bookTokenTTL/time.Second)+5 {
		t.Fatalf("exp 不应超过 TTL: %d", c.Exp)
	}
}

func TestValidBookID(t *testing.T) {
	ok := []string{"0123456789abcdef", "abc-DEF_123", "a"}
	bad := []string{"", "../etc/passwd", "a/b", "有中文", strings.Repeat("a", 65), "a b"}
	for _, s := range ok {
		if !validBookID(s) {
			t.Fatalf("validBookID(%q) = false, want true", s)
		}
	}
	for _, s := range bad {
		if validBookID(s) {
			t.Fatalf("validBookID(%q) = true, want false", s)
		}
	}
}

func TestAcceptsGzipAndCompressible(t *testing.T) {
	cases := map[string]bool{
		"gzip":              true,
		"deflate, gzip;q=1": true,
		"identity":          false,
		"":                  false,
		"br":                false,
	}
	for h, want := range cases {
		if got := acceptsGzip(h); got != want {
			t.Fatalf("acceptsGzip(%q) = %v, want %v", h, got, want)
		}
	}
	if !compressible("application/json; charset=utf-8") {
		t.Fatal("JSON 应可压缩")
	}
	if !compressible("text/plain") {
		t.Fatal("text 应可压缩")
	}
	if compressible("image/png") {
		t.Fatal("图片不应压缩")
	}
}

func TestValidBookAssetPath(t *testing.T) {
	ok := []string{"OEBPS/Images/a.png", "EPUB/images/cover.jpg", "a/b/c.webp", "图 1.jpeg"}
	bad := []string{
		"", "/abs/a.png", "../a.png", "OEBPS/../../etc/a.png", `OEBPS\a.png`,
		".hidden.png", "OEBPS/a.txt", "OEBPS/a.html", "OEBPS/noext",
		strings.Repeat("a/", 300) + "b.png",
	}
	for _, p := range ok {
		if !validBookAssetPath(p) {
			t.Fatalf("validBookAssetPath(%q) = false, want true", p)
		}
	}
	for _, p := range bad {
		if validBookAssetPath(p) {
			t.Fatalf("validBookAssetPath(%q) = true, want false", p)
		}
	}
}
