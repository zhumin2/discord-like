package handlers

// 读书服务（talebook-go）反代。
//
// 为什么不直接让客户端连 talebook-go：
//   - 鉴权：talebook-go 只认带 sub 的 JWT，Chord 的 token 是 uid；两边密钥要共享
//   - 端口：talebook-go 默认也是 8081，且 /v1 书库/正文接口本身不做鉴权
//   - 压缩：talebook-go 不 gzip，章节正文最大约 174KB，窄带链路上很慢
//
// 这里由 Chord 后端校验登录 + 仅服主可用，再用用户 ID 换发一个短时 token
// 转发到 talebook-go；同时补 gzip。talebook-go 只监听 127.0.0.1 即可。

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"io"
	"mime/multipart"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"

	"chord/server/internal/auth"
	"chord/server/internal/models"
)

const (
	bookTokenTTL = 10 * time.Minute
	bookMaxBody  = 32 << 20 // 32MB，防止上游异常响应把内存打满
	bookGzipMin  = 512      // 小于这个不值得压缩
	bookOwnerKey = "booksUsername"
)

type bookProxy struct {
	base   *url.URL
	secret []byte
	owner  string
	client *http.Client
}

func newBookProxy(s *Server) *bookProxy {
	if s.Cfg == nil {
		return nil
	}
	base := strings.TrimSpace(s.Cfg.BooksBase)
	if base == "" {
		return nil
	}
	u, err := url.Parse(strings.TrimRight(base, "/"))
	if err != nil || u.Scheme == "" || u.Host == "" {
		return nil
	}
	return &bookProxy{
		base:   u,
		secret: []byte(s.Cfg.BooksJWTSecret),
		owner:  strings.TrimSpace(s.Cfg.BooksOwner),
		client: &http.Client{Timeout: 30 * time.Second},
	}
}

// token 换发 talebook-go 认识的 HS256 JWT（它按 sub 识别用户、按 exp 过期）。
func (p *bookProxy) token(uid, username string) string {
	enc := base64.RawURLEncoding
	header := enc.EncodeToString([]byte(`{"alg":"HS256","typ":"JWT"}`))
	claims, _ := json.Marshal(map[string]interface{}{
		"sub":  uid,
		"name": username,
		"iss":  "chord",
		"iat":  time.Now().Unix(),
		"exp":  time.Now().Add(bookTokenTTL).Unix(),
	})
	payload := enc.EncodeToString(claims)
	signing := header + "." + payload
	mac := hmac.New(sha256.New, p.secret)
	_, _ = mac.Write([]byte(signing))
	return signing + "." + enc.EncodeToString(mac.Sum(nil))
}

// requireBooks：功能开关 + 仅服主。挂在 /api/books 分组上。
func (s *Server) requireBooks(c *gin.Context) {
	if s.books == nil {
		fail(c, 404, "阅读功能未启用")
		c.Abort()
		return
	}
	if s.books.owner == "" {
		fail(c, 403, "书库未配置 BOOKS_OWNER")
		c.Abort()
		return
	}
	var u models.User
	if err := s.DB.Select("id", "username").
		Where("id = ?", auth.UserID(c)).First(&u).Error; err != nil {
		fail(c, 401, "用户不存在")
		c.Abort()
		return
	}
	if !strings.EqualFold(u.Username, s.books.owner) {
		fail(c, 403, "书库仅对服主开放")
		c.Abort()
		return
	}
	c.Set(bookOwnerKey, u.Username)
	c.Next()
}

func validBookID(s string) bool {
	if s == "" || len(s) > 64 {
		return false
	}
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') ||
			(r >= '0' && r <= '9') || r == '-' || r == '_' {
			continue
		}
		return false
	}
	return true
}

// bookImageExts 是章节插图允许的扩展名。取图接口只放行图片，
// 不让 EPUB 里的任意文件（xhtml/字体/脚本）经反代被读出来。
var bookImageExts = map[string]bool{
	".jpg": true, ".jpeg": true, ".png": true, ".gif": true, ".webp": true, ".bmp": true,
}

// validBookAssetPath 校验 EPUB 内的图片路径：拒绝绝对路径、上跳、反斜杠与非图片扩展名。
func validBookAssetPath(p string) bool {
	if p == "" || len(p) > 512 || strings.HasPrefix(p, "/") ||
		strings.HasPrefix(p, ".") || strings.Contains(p, "..") || strings.ContainsRune(p, '\\') {
		return false
	}
	dot := strings.LastIndexByte(p, '.')
	if dot < 0 {
		return false
	}
	return bookImageExts[strings.ToLower(p[dot:])]
}

func acceptsGzip(v string) bool {
	for _, part := range strings.Split(v, ",") {
		if strings.Contains(strings.ToLower(part), "gzip") {
			return true
		}
	}
	return false
}

func compressible(ct string) bool {
	ct = strings.ToLower(ct)
	return strings.HasPrefix(ct, "application/json") || strings.HasPrefix(ct, "text/")
}

// bookUpstream 把请求转发到 talebook-go 的 /v1 路径，并补充 gzip。
func (s *Server) bookUpstream(c *gin.Context, v1Path string) {
	p := s.books
	target := *p.base
	target.Path = strings.TrimRight(target.Path, "/") + v1Path
	target.RawQuery = c.Request.URL.RawQuery

	ctx, cancel := context.WithTimeout(c.Request.Context(), 30*time.Second)
	defer cancel()

	var body io.Reader
	if c.Request.Method == http.MethodPost || c.Request.Method == http.MethodPut {
		buf, err := io.ReadAll(io.LimitReader(c.Request.Body, bookMaxBody))
		if err != nil {
			fail(c, 400, "请求体读取失败")
			return
		}
		body = bytes.NewReader(buf)
	}
	req, err := http.NewRequestWithContext(ctx, c.Request.Method, target.String(), body)
	if err != nil {
		fail(c, 500, "构建书库请求失败")
		return
	}
	req.Header.Set("Authorization", "Bearer "+p.token(auth.UserID(c), c.GetString(bookOwnerKey)))
	// 压缩由本层负责，让上游直接给原文
	req.Header.Set("Accept-Encoding", "identity")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}

	resp, err := p.client.Do(req)
	if err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			fail(c, 504, "书库服务响应超时")
			return
		}
		fail(c, 502, "书库服务不可用")
		return
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, bookMaxBody))
	if err != nil {
		fail(c, 502, "读取书库响应失败")
		return
	}

	w := c.Writer
	ct := resp.Header.Get("Content-Type")
	if ct == "" {
		ct = "application/octet-stream"
	}
	w.Header().Set("Content-Type", ct)
	if strings.HasPrefix(strings.ToLower(ct), "image/") {
		// 封面是私人的，不按公共资源缓存
		w.Header().Set("Cache-Control", "private, max-age=3600")
	} else if cc := resp.Header.Get("Cache-Control"); cc != "" {
		w.Header().Set("Cache-Control", cc)
	}
	if et := resp.Header.Get("ETag"); et != "" {
		w.Header().Set("ETag", et)
	}

	if acceptsGzip(c.GetHeader("Accept-Encoding")) && len(data) >= bookGzipMin && compressible(ct) {
		var buf bytes.Buffer
		zw := gzip.NewWriter(&buf)
		_, _ = zw.Write(data)
		_ = zw.Close()
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("Vary", "Accept-Encoding")
		w.Header().Set("Content-Length", strconv.Itoa(buf.Len()))
		w.WriteHeader(resp.StatusCode)
		_, _ = w.Write(buf.Bytes())
		return
	}
	w.Header().Set("Content-Length", strconv.Itoa(len(data)))
	w.WriteHeader(resp.StatusCode)
	_, _ = w.Write(data)
}

// ---------- 路由处理 ----------

func (s *Server) BooksList(c *gin.Context) { s.bookUpstream(c, "/v1/books") }

func (s *Server) BooksDetail(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	s.bookUpstream(c, "/v1/books/"+url.PathEscape(sid))
}

func (s *Server) BooksCover(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	s.bookUpstream(c, "/v1/books/"+url.PathEscape(sid)+"/cover")
}

func (s *Server) BooksChapters(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	s.bookUpstream(c, "/v1/books/"+url.PathEscape(sid)+"/chapters")
}

func (s *Server) BooksContent(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	s.bookUpstream(c, "/v1/books/"+url.PathEscape(sid)+"/content")
}

func (s *Server) BooksProgress(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	s.bookUpstream(c, "/v1/books/"+url.PathEscape(sid)+"/progress")
}

// BooksAsset 取章节插图（EPUB 内的图片文件）。路径只放行图片扩展名，
// 真正的文件查找在 talebook-go 里做，只按 ZIP 内精确路径匹配。
func (s *Server) BooksAsset(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	if !validBookAssetPath(c.Query("path")) {
		fail(c, 400, "图片路径不合法")
		return
	}
	s.bookUpstream(c, "/v1/books/"+url.PathEscape(sid)+"/asset")
}

func (s *Server) BooksShelf(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	// talebook-go 的书架接口是 /v1/me/shelf/{sid}（不是 /v1/books/...）
	s.bookUpstream(c, "/v1/me/shelf/"+url.PathEscape(sid))
}

// ---------- 书库管理（导入 / 删除 / 重扫） ----------

const bookImportMax = 200 << 20 // 与 talebook-go 的上限一致

// BooksImport 接收客户端上传的 EPUB/TXT，转成 multipart 转发给 talebook-go。
// 文件先落到内存上限内再转发：单本最大 200MB，超出直接 413。
func (s *Server) BooksImport(c *gin.Context) {
	p := s.books
	fileHeader, err := c.FormFile("file")
	if err != nil {
		fail(c, 400, "缺少文件（字段 file）")
		return
	}
	if fileHeader.Size > bookImportMax {
		fail(c, 413, "文件太大（上限 200MB）")
		return
	}
	src, err := fileHeader.Open()
	if err != nil {
		fail(c, 400, "文件读取失败")
		return
	}
	defer src.Close()

	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	part, err := mw.CreateFormFile("file", fileHeader.Filename)
	if err != nil {
		fail(c, 500, "构建上传请求失败")
		return
	}
	if _, err := io.Copy(part, io.LimitReader(src, bookImportMax)); err != nil {
		fail(c, 400, "文件读取失败")
		return
	}
	_ = mw.Close()

	target := *p.base
	target.Path = strings.TrimRight(target.Path, "/") + "/v1/books/import"
	ctx, cancel := context.WithTimeout(c.Request.Context(), 120*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, target.String(), &buf)
	if err != nil {
		fail(c, 500, "构建书库请求失败")
		return
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	req.Header.Set("Authorization", "Bearer "+p.token(auth.UserID(c), c.GetString(bookOwnerKey)))

	resp, err := p.client.Do(req)
	if err != nil {
		fail(c, 502, "书库服务不可用")
		return
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	c.Data(resp.StatusCode, "application/json; charset=utf-8", data)
}

// BooksDelete 删除一本书（文件 + 索引）。
func (s *Server) BooksDelete(c *gin.Context) {
	sid := c.Param("sid")
	if !validBookID(sid) {
		fail(c, 400, "书籍 ID 无效")
		return
	}
	s.bookMutation(c, http.MethodDelete, "/v1/books/"+url.PathEscape(sid)+"/delete")
}

// BooksRescan 重新扫描书库目录（往目录里手动放书之后用）。
func (s *Server) BooksRescan(c *gin.Context) {
	s.bookMutation(c, http.MethodPost, "/v1/books/rescan")
}

// bookMutation 转发一个无请求体的写操作，把上游的状态码与响应原样带回。
func (s *Server) bookMutation(c *gin.Context, method, v1Path string) {
	p := s.books
	target := *p.base
	target.Path = strings.TrimRight(target.Path, "/") + v1Path
	ctx, cancel := context.WithTimeout(c.Request.Context(), 60*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, method, target.String(), nil)
	if err != nil {
		fail(c, 500, "构建书库请求失败")
		return
	}
	req.Header.Set("Authorization", "Bearer "+p.token(auth.UserID(c), c.GetString(bookOwnerKey)))
	resp, err := p.client.Do(req)
	if err != nil {
		fail(c, 502, "书库服务不可用")
		return
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	c.Data(resp.StatusCode, "application/json; charset=utf-8", data)
}
