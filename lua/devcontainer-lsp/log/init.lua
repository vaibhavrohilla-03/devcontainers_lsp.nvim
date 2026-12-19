local config = require('devcontainer-lsp.config')
return require('devcontainer-lsp.log.logger').make_registry('devcontainer-lsp', config.log)
