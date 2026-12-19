package utils

import (
	"net/http"

	"github.com/gin-gonic/gin"
)

type GinCustomWriter struct {
	gin.ResponseWriter

	customCode int
}

func NewGinCustomWriter(c *gin.Context, code int) *GinCustomWriter {
	return &GinCustomWriter{
		ResponseWriter: c.Writer,
		customCode:     code,
	}
}

// WriteHeader keeps overriding the status of content-bearing responses (the
// SPA fallback serves index.html with a soft 404), but passes the statuses
// that http.ServeContent decides itself after evaluating the request
// preconditions and Range header through untouched: 304 Not Modified,
// 206 Partial Content, 412 Precondition Failed, 416 Range Not Satisfiable.
// Rewriting those back to customCode used to turn every conditional GET
// (If-Modified-Since match) into "200 + empty body", which poisoned browser
// caches: the disk sub-menu showed 未上报 on every server page but the first,
// and expired JS/CSS assets risked a blank page after cache expiry.
func (w *GinCustomWriter) WriteHeader(code int) {
	switch code {
	case http.StatusNotModified, http.StatusPartialContent, http.StatusPreconditionFailed,
		http.StatusRequestedRangeNotSatisfiable:
		w.ResponseWriter.WriteHeader(code)
	default:
		w.ResponseWriter.WriteHeader(w.customCode)
	}
}
