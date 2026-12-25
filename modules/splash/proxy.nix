cfg: ''
  {
    admin off
    auto_https off
    persist_config off
  }
  (upstream) {
    reverse_proxy ${cfg.listenAddress}:${toString cfg.port} {
      header_up Host 127.0.0.1:${toString cfg.port}
    }
  }
  :${toString cfg.tailscale.proxyPort} {
    bind 127.0.0.1

    @models {
      method GET HEAD
      path /v1/models
    }
    @inference {
      method POST
      path /v1/chat/completions /v1/chat/completions/count_tokens /v1/completions /v1/messages /v1/messages/count_tokens /v1/responses
    }
    @health {
      method GET
      path /splash-health
    }
    handle @health {
      route {
        ${
          if cfg.mode == "user" then
            ''
              root * ${builtins.toJSON cfg.stateDir}
              @idle file /paused /stopped
              respond @idle "idle"
              @sync file /syncing
              respond @sync "syncing"
            ''
          else
            ""
        }
        rewrite * /v1/models
        import upstream
      }
    }
    handle @models {
      import upstream
    }
    handle @inference {
      import upstream
    }
    handle {
      respond 404
    }
  }
''
