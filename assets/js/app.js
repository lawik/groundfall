import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/groundfall"
import topbar from "../vendor/topbar"
import TerminalHook from "./hooks/terminal.js"

// Keeps a log pane scrolled to its end as lines arrive, unless the
// reader has scrolled up to look at something.
const TailHook = {
  mounted() {
    this.el.scrollTop = this.el.scrollHeight
  },
  beforeUpdate() {
    this.atEnd = this.el.scrollHeight - this.el.scrollTop - this.el.clientHeight < 40
  },
  updated() {
    if (this.atEnd) this.el.scrollTop = this.el.scrollHeight
  },
}

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, Terminal: TerminalHook, Tail: TailHook},
})

topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

liveSocket.connect()
window.liveSocket = liveSocket
