// Gin benchmark app: gin.New() + gin.Recovery(), which is gin.Default() without its request logger.
package main

import (
	"database/sql"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"

	"github.com/gin-gonic/gin"
	_ "github.com/mattn/go-sqlite3"
)

const (
	sqlFind = "SELECT id, name, value FROM items WHERE id = ?"
	sqlList = "SELECT id, name, value FROM items ORDER BY id LIMIT ?"
)

type message struct {
	Message string `json:"message"`
}

type route struct {
	Route string `json:"route"`
	ID    string `json:"id"`
}

type row struct {
	ID    int64  `json:"id"`
	Name  string `json:"name"`
	Value int64  `json:"value"`
}

type item struct {
	ID    int
	Name  string
	Price int
}

func env(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

// appDir is the app directory, found from the executable (bin/gin), so the server starts from any directory.
func appDir() string {
	exe, err := os.Executable()
	if err != nil {
		log.Fatal(err)
	}
	if exe, err = filepath.EvalSymlinks(exe); err != nil {
		log.Fatal(err)
	}
	return filepath.Dir(filepath.Dir(exe))
}

func openDB(dir string) *sql.DB {
	path := env("BENCH_DB", filepath.Join(dir, "..", "..", "db", "bench.sqlite3"))
	pool, err := strconv.Atoi(env("BENCH_DB_POOL", "4"))
	if err != nil {
		log.Fatal(err)
	}
	db, err := sql.Open("sqlite3", path)
	if err != nil {
		log.Fatal(err)
	}
	db.SetMaxOpenConns(pool)
	db.SetMaxIdleConns(pool)
	if err := db.Ping(); err != nil {
		log.Fatal(err)
	}
	return db
}

func main() {
	dir := appDir()
	db := openDB(dir)

	items := make([]item, 20)
	for i := range items {
		items[i] = item{ID: i + 1, Name: fmt.Sprintf("Item %d & <co>", i+1), Price: (i + 1) * 7}
	}

	gin.SetMode(gin.ReleaseMode)
	router := gin.New()
	router.Use(gin.Recovery())
	router.LoadHTMLFiles(filepath.Join(dir, "templates", "items.tmpl"))

	router.GET("/plaintext", func(c *gin.Context) {
		c.String(http.StatusOK, "Hello, World!")
	})

	router.GET("/json", func(c *gin.Context) {
		c.JSON(http.StatusOK, message{Message: "Hello, World!"})
	})

	router.GET("/template", func(c *gin.Context) {
		c.HTML(http.StatusOK, "items.tmpl", gin.H{"items": items})
	})

	for n := 0; n < 100; n++ {
		name := fmt.Sprintf("resource%d", n)
		router.GET(fmt.Sprintf("/api/v1/resource%d/:id", n), func(c *gin.Context) {
			c.JSON(http.StatusOK, route{Route: name, ID: c.Param("id")})
		})
	}

	router.GET("/db/item/:id", func(c *gin.Context) {
		id, err := strconv.ParseInt(c.Param("id"), 10, 64)
		if err != nil {
			c.String(http.StatusNotFound, "Not Found")
			return
		}
		var r row
		err = db.QueryRowContext(c.Request.Context(), sqlFind, id).Scan(&r.ID, &r.Name, &r.Value)
		if errors.Is(err, sql.ErrNoRows) {
			c.String(http.StatusNotFound, "Not Found")
			return
		}
		if err != nil {
			c.AbortWithError(http.StatusInternalServerError, err)
			return
		}
		c.JSON(http.StatusOK, r)
	})

	router.GET("/db/items", func(c *gin.Context) {
		rows, err := db.QueryContext(c.Request.Context(), sqlList, 20)
		if err != nil {
			c.AbortWithError(http.StatusInternalServerError, err)
			return
		}
		defer rows.Close()
		list := make([]row, 0, 20)
		for rows.Next() {
			var r row
			if err := rows.Scan(&r.ID, &r.Name, &r.Value); err != nil {
				c.AbortWithError(http.StatusInternalServerError, err)
				return
			}
			list = append(list, r)
		}
		if err := rows.Err(); err != nil {
			c.AbortWithError(http.StatusInternalServerError, err)
			return
		}
		c.JSON(http.StatusOK, list)
	})

	if err := router.Run(env("HOST", "127.0.0.1") + ":" + env("PORT", "3000")); err != nil {
		log.Fatal(err)
	}
}
