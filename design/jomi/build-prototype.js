// Builds prototype.html: inlines the Jomi state SVGs (as data URIs) and the app icon.
const fs = require('fs'), path = require('path');
const states = ['idle', 'listen', 'think', 'speak', 'success', 'oops'];
const imgs = Object.fromEntries(states.map(s => [s, 'data:image/svg+xml;base64,' + fs.readFileSync(path.join(__dirname, `jomi-${s}.svg`)).toString('base64')]));
const icon = 'data:image/png;base64,' + fs.readFileSync(path.join(__dirname, '../../website/assets/icon-64.png')).toString('base64');
const tpl = fs.readFileSync(path.join(__dirname, 'prototype.template.html'), 'utf8');
fs.writeFileSync(path.join(__dirname, 'prototype.html'), tpl.replace('/*JOMI_IMAGES*/{}', JSON.stringify(imgs)).replace('/*ICON*/', icon));
console.log('prototype.html written');
