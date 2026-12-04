import {Terminal} from "../../vendor/xterm/xterm.js"
import {FitAddon} from "../../vendor/xterm/addon-fit.js"

// Base64 -> Uint8Array without atob-string mangling of binary data
function decodeBase64(data) {
  const binary = atob(data)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i)
  return bytes
}

const TerminalHook = {
  mounted() {
    this.term = new Terminal({
      cursorBlink: true,
      fontSize: 14,
      fontFamily: "ui-monospace, SFMono-Regular, Menlo, monospace",
      theme: {background: "#000000"},
    })
    this.fitAddon = new FitAddon()
    this.term.loadAddon(this.fitAddon)
    this.term.open(this.el)
    this.fitAddon.fit()

    this.term.onData(data => this.pushEvent("input", {data}))

    this.handleEvent("terminal_output", ({data}) => {
      this.term.write(decodeBase64(data))
    })

    this.handleEvent("terminal_reset", () => this.term.reset())

    this.resizeListener = () => {
      this.fitAddon.fit()
      this.pushEvent("resize", {cols: this.term.cols, rows: this.term.rows})
    }
    window.addEventListener("resize", this.resizeListener)

    this.pushEvent("ready", {cols: this.term.cols, rows: this.term.rows})
    this.term.focus()
  },

  destroyed() {
    window.removeEventListener("resize", this.resizeListener)
    if (this.term) this.term.dispose()
  },
}

export default TerminalHook
