vcl 4.1;

backend default {
    .host = "127.0.0.1";
    .port = "8080";
}

sub vcl_recv {
    if (req.restarts == 0 && !req.http.X-Forwarded-For) {
        set req.http.X-Forwarded-For = client.ip;
    }

    if (req.method != "GET" && req.method != "HEAD" && req.method != "POST" &&
        req.method != "PUT" && req.method != "DELETE" && req.method != "OPTIONS") {
        return (synth(405, "Method Not Allowed"));
    }

    if (req.url ~ "^/(admin|wp-admin|login|server-status|privado|digest|mixto|grupo|proyectos)" || req.http.Authorization) {
        return (pass);
    }
}

sub vcl_deliver {
    unset resp.http.X-Powered-By;
    unset resp.http.Server;
    unset resp.http.Via;
    unset resp.http.X-Varnish;
}
