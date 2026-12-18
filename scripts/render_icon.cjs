// Run with Node.js and @resvg/resvg-js 2.6.2 available on NODE_PATH.
const { Resvg } = require('@resvg/resvg-js')
const fs = require('node:fs')
const path = require('node:path')

const root = path.resolve(__dirname, '..')
const art = fs.readFileSync(path.join(root, 'Design/IconSource.svg'), 'utf8')
const destination = path.join(root, 'PowerFlow/Assets.xcassets/AppIcon.appiconset')

for (const size of [16, 32, 64, 128, 256, 512, 1024]) {
  const source = size <= 32
    ? art.replace('stroke-width="82"', 'stroke-width="96"')
         .replace('id="small" opacity="0"', 'id="small" opacity="1"')
    : art
  const renderer = new Resvg(source, { fitTo: { mode: 'width', value: size } })
  fs.writeFileSync(path.join(destination, 'icon_' + size + '.png'), renderer.render().asPng())
}
