//go:build embed

package web

import (
	"bytes"
	"io"
	"io/fs"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
)

const canvasPath = "/infinite-canvas/"

type canvasFrontend struct {
	files fs.FS
	index []byte
}

func embeddedCanvas() canvasFrontend {
	files, err := fs.Sub(frontendFS, "dist/infinite-canvas")
	if err != nil {
		return canvasFrontend{}
	}
	index, err := fs.ReadFile(files, "index.html")
	if err != nil {
		return canvasFrontend{}
	}
	return canvasFrontend{files: files, index: index}
}

func (s canvasFrontend) serve(c *gin.Context) bool {
	requestPath := c.Request.URL.Path
	if requestPath != strings.TrimSuffix(canvasPath, "/") && !strings.HasPrefix(requestPath, canvasPath) {
		return false
	}
	defer c.Abort()

	if c.Request.Method != http.MethodGet && c.Request.Method != http.MethodHead {
		c.Header("Allow", "GET, HEAD")
		c.Status(http.StatusMethodNotAllowed)
		return true
	}
	if s.files == nil {
		c.Status(http.StatusNotFound)
		return true
	}
	if !strings.HasPrefix(requestPath, canvasPath) {
		location := canvasPath
		if c.Request.URL.RawQuery != "" {
			location += "?" + c.Request.URL.RawQuery
		}
		c.Redirect(http.StatusPermanentRedirect, location)
		return true
	}

	asset := strings.TrimPrefix(requestPath, canvasPath)
	if asset == "" || asset == "index.html" || isCanvasPage(asset) {
		applyHTMLNoCacheHeaders(c.Writer.Header())
		// Allow browser-managed media without relaxing the gateway's script rules.
		if policy := c.Writer.Header().Get("Content-Security-Policy"); policy != "" && !strings.Contains(strings.ToLower(policy), "media-src") {
			c.Header("Content-Security-Policy", strings.TrimRight(policy, "; ")+"; media-src 'self' https: blob: data:")
		}
		http.ServeContent(c.Writer, c.Request, "index.html", time.Time{}, bytes.NewReader(s.index))
		return true
	}

	file, err := s.files.Open(asset)
	if err != nil {
		c.Status(http.StatusNotFound)
		return true
	}
	defer file.Close()
	info, err := file.Stat()
	content, seekable := file.(io.ReadSeeker)
	if err != nil || !info.Mode().IsRegular() || !seekable {
		c.Status(http.StatusNotFound)
		return true
	}
	applyStaticAssetCacheHeaders(c.Writer.Header(), asset)
	http.ServeContent(c.Writer, c.Request, info.Name(), info.ModTime(), content)
	return true
}

func isCanvasPage(asset string) bool {
	asset = strings.TrimSuffix(asset, "/")
	switch asset {
	case "assets", "canvas", "create", "create/history", "prompts":
		return true
	}
	section, id, ok := strings.Cut(asset, "/")
	return ok && section == "canvas" && id != "" && id != "." && id != ".." && !strings.Contains(id, "/")
}
