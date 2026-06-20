// Tailwind v3 config for Nerve. Scans heex/ex for classes and wires the
// heroicons plugin (icons referenced as `hero-<name>` in CoreComponents.icon/1).
const plugin = require("tailwindcss/plugin")
const fs = require("fs")
const path = require("path")

module.exports = {
  content: [
    "./js/**/*.js",
    "../lib/nerve_web.ex",
    "../lib/nerve_web/**/*.*ex",
  ],
  theme: {
    extend: {},
  },
  plugins: [
    plugin(({ addVariant }) => addVariant("phx-click-loading", [".phx-click-loading&", ".phx-click-loading &"])),
    plugin(({ addVariant }) => addVariant("phx-submit-loading", [".phx-submit-loading&", ".phx-submit-loading &"])),
    plugin(({ addVariant }) => addVariant("phx-change-loading", [".phx-change-loading&", ".phx-change-loading &"])),

    // Embed Heroicons (deps/heroicons) as `hero-<name>` / `hero-<name>-solid` utilities.
    plugin(function ({ matchComponents, theme }) {
      const iconsDir = path.join(__dirname, "../deps/heroicons/optimized")
      const values = {}
      const variants = [
        ["", "/24/outline"],
        ["-solid", "/24/solid"],
        ["-mini", "/20/solid"],
      ]
      variants.forEach(([suffix, dir]) => {
        const full = path.join(iconsDir, dir)
        if (!fs.existsSync(full)) return
        fs.readdirSync(full).forEach((file) => {
          const name = path.basename(file, ".svg") + suffix
          values[name] = { name, fullPath: path.join(full, file) }
        })
      })
      matchComponents(
        {
          hero: ({ name, fullPath }) => {
            const content = fs.readFileSync(fullPath).toString().replace(/\r?\n|\r/g, "")
            return {
              "--hero-bg": `url('data:image/svg+xml;utf8,${content}')`,
              "-webkit-mask": "var(--hero-bg)",
              mask: "var(--hero-bg)",
              "background-color": "currentColor",
              display: "inline-block",
              width: theme("spacing.5"),
              height: theme("spacing.5"),
            }
          },
        },
        { values },
      )
    }),
  ],
}
