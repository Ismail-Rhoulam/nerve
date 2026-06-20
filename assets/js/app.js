// Nerve operator surface — LiveView socket bootstrap.
// The real-time approval queue (.docs/02) rides this socket: PubSub pushes new
// drafts and the LiveView streams them in without a page reload.
import "phoenix_html"
import { Socket } from "phoenix"
import { LiveSocket } from "phoenix_live_view"

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  .getAttribute("content")

const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: { _csrf_token: csrfToken },
})

// Show a thin progress bar on live navigation.
window.addEventListener("phx:page-loading-start", () => document.body.classList.add("phx-loading"))
window.addEventListener("phx:page-loading-stop", () => document.body.classList.remove("phx-loading"))

liveSocket.connect()
window.liveSocket = liveSocket
