// server [CERTIFICATE KEY]; WORKERS=n threads (default 1). Prints its port.
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include "h2o.h"
#include "h2o/http1.h"
#include "h2o/http2.h"

static char chunk[65536], names[30][16], values[30][16];
static size_t name_len[30], value_len[30];
static h2o_globalconf_t config;
static SSL_CTX *ssl_ctx;
static struct sockaddr_in addr = {.sin_family = AF_INET};

// one listener for each thread, so that the kernel spreads the connections
static int listener(void)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0), on = 1;
    socklen_t len = sizeof(addr);
    if (fd < 0 || setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, sizeof(on)) || bind(fd, (void *)&addr, len) || listen(fd, SOMAXCONN) ||
        getsockname(fd, (void *)&addr, &len))
        exit(1);
    fcntl(fd, F_SETFL, O_NONBLOCK);
    return fd;
}

struct many { h2o_generator_t super; size_t left; };

static void many_proceed(h2o_generator_t *g, h2o_req_t *req)
{
    struct many *self = (void *)g;
    size_t n = self->left < sizeof(chunk) ? self->left : sizeof(chunk);
    self->left -= n;
    h2o_iovec_t v = h2o_iovec_init(chunk, n);
    h2o_send(req, &v, 1, self->left ? H2O_SEND_STATE_IN_PROGRESS : H2O_SEND_STATE_FINAL);
}
static void done(h2o_req_t *req)
{
    req->res.status = 200;
    req->res.reason = "OK";
    req->res.content_length = 0;
    h2o_send_inline(req, H2O_STRLIT(""));
}
static int upload_chunk(void *ctx, int is_end)
{
    h2o_req_t *req = ctx;
    if (is_end)
        done(req);
    else
        req->proceed_req(req, NULL);
    return 0;
}
static int on_req(h2o_handler_t *self, h2o_req_t *req)
{
    h2o_iovec_t p = req->path_normalized;
    if (h2o_memis(p.base, p.len, H2O_STRLIT("/upload"))) {
        if (req->proceed_req == NULL) {
            done(req);
        } else {
            req->write_req.cb = upload_chunk;
            req->write_req.ctx = req;
            req->proceed_req(req, NULL);
        }
        return 0;
    }
    req->res.status = 200;
    req->res.reason = "OK";
    if (h2o_memis(p.base, p.len, H2O_STRLIT("/bytes"))) {
        struct many *g = h2o_mem_alloc_pool(&req->pool, *g, 1);
        g->super = (h2o_generator_t){many_proceed, NULL};
        g->left = req->query_at != SIZE_MAX ? strtoull(req->path.base + req->query_at + 3, NULL, 10) : 0;
        req->res.content_length = g->left;
        h2o_start_response(req, &g->super);
        many_proceed(&g->super, req);
    } else if (h2o_memis(p.base, p.len, H2O_STRLIT("/headers"))) {
        for (int i = 0; i != 30; ++i)
            h2o_add_header_by_str(&req->pool, &req->res.headers, names[i], name_len[i], 1, NULL, values[i], value_len[i]);
        req->res.content_length = 2;
        h2o_send_inline(req, H2O_STRLIT("ok"));
    } else {
        h2o_add_header(&req->pool, &req->res.headers, H2O_TOKEN_CONTENT_TYPE, NULL, H2O_STRLIT("text/plain"));
        req->res.content_length = 13;
        h2o_send_inline(req, H2O_STRLIT("Hello, World!"));
    }
    return 0;
}

struct worker { h2o_context_t ctx; h2o_accept_ctx_t accept; };

static void on_accept(h2o_socket_t *listener, const char *err)
{
    struct worker *w = listener->data;
    h2o_socket_t *sock;
    if (err == NULL && (sock = h2o_evloop_socket_accept(listener)) != NULL)
        h2o_accept(&w->accept, sock);
}
static void *run(void *fd)
{
    struct worker *w = h2o_mem_alloc(sizeof(*w));
    memset(w, 0, sizeof(*w));
    h2o_context_init(&w->ctx, h2o_evloop_create(), &config);
    w->accept.ctx = &w->ctx;
    w->accept.hosts = config.hosts;
    w->accept.ssl_ctx = ssl_ctx;
    h2o_socket_t *s = h2o_evloop_socket_create(w->ctx.loop, (int)(intptr_t)fd, H2O_SOCKET_FLAG_DONT_READ);
    s->data = w;
    h2o_socket_read_start(s, on_accept);
    while (1)
        h2o_evloop_run(w->ctx.loop, INT32_MAX);
    return NULL;
}
int main(int argc, char **argv)
{
    signal(SIGPIPE, SIG_IGN);
    memset(chunk, 'x', sizeof(chunk));
    for (int i = 0; i != 30; ++i) {
        name_len[i] = sprintf(names[i], "x-field-%d", i);
        value_len[i] = sprintf(values[i], "value %d", i);
    }
    h2o_config_init(&config);
    h2o_hostconf_t *host = h2o_config_register_host(&config, h2o_iovec_init(H2O_STRLIT("default")), 65535);
    h2o_pathconf_t *path = h2o_config_register_path(host, "/", 0);
    h2o_handler_t *handler = h2o_create_handler(path, sizeof(*handler));
    handler->on_req = on_req;
    handler->supports_request_streaming = 1;
    if (argc > 2) {
        ssl_ctx = SSL_CTX_new(TLS_server_method());
        if (SSL_CTX_use_certificate_chain_file(ssl_ctx, argv[1]) != 1 || SSL_CTX_use_PrivateKey_file(ssl_ctx, argv[2], SSL_FILETYPE_PEM) != 1)
            return 1;
        h2o_ssl_register_alpn_protocols(ssl_ctx, h2o_http2_alpn_protocols);
    }
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int first = listener();
    int n = getenv("WORKERS") ? atoi(getenv("WORKERS")) : 1;
    for (int i = 1; i < n; ++i) {
        pthread_t t;
        pthread_create(&t, NULL, run, (void *)(intptr_t)listener());
    }
    printf("%d\n", ntohs(addr.sin_port));
    fflush(stdout);
    run((void *)(intptr_t)first);
}
