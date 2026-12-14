//go:build embed

package web

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"testing/fstest"

	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/require"
)

func TestCanvasFrontendRouting(t *testing.T) {
	c := canvasFrontend{
		files: fstest.MapFS{"assets/entry-abcdefgh.js": {Data: []byte("export {}")}},
		index: []byte("<title>Canvas</title>"),
	}
	r := gin.New()
	r.Use(func(ctx *gin.Context) {
		ctx.Header("Content-Security-Policy", "script-src 'self'")
		if !c.serve(ctx) {
			ctx.Next()
		}
	})
	r.GET("/v1/models", func(ctx *gin.Context) { ctx.Status(http.StatusNoContent) })

	for _, tc := range []struct {
		name, method, path string
		status             int
		body               string
	}{
		{"redirect", http.MethodGet, "/infinite-canvas?open=1", http.StatusPermanentRedirect, ""},
		{"root", http.MethodGet, "/infinite-canvas/", http.StatusOK, "<title>Canvas</title>"},
		{"project", http.MethodGet, "/infinite-canvas/canvas/project-id", http.StatusOK, "<title>Canvas</title>"},
		{"head", http.MethodHead, "/infinite-canvas/create/history", http.StatusOK, ""},
		{"asset", http.MethodGet, "/infinite-canvas/assets/entry-abcdefgh.js", http.StatusOK, "export {}"},
		{"missing asset", http.MethodGet, "/infinite-canvas/assets/missing.js", http.StatusNotFound, "404 page not found"},
		{"post", http.MethodPost, "/infinite-canvas/", http.StatusMethodNotAllowed, ""},
		{"gateway", http.MethodGet, "/v1/models", http.StatusNoContent, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			out := httptest.NewRecorder()
			r.ServeHTTP(out, httptest.NewRequest(tc.method, tc.path, nil))
			require.Equal(t, tc.status, out.Code)
			if tc.name == "redirect" {
				require.Equal(t, "/infinite-canvas/?open=1", out.Header().Get("Location"))
			} else {
				require.Equal(t, tc.body, out.Body.String())
			}
			switch tc.name {
			case "root", "project", "head":
				require.Contains(t, out.Header().Get("Cache-Control"), "no-store")
				require.Contains(t, out.Header().Get("Content-Security-Policy"), "script-src 'self'")
			case "asset":
				require.Equal(t, staticAssetsCacheControl, out.Header().Get("Cache-Control"))
			}
		})
	}
}
