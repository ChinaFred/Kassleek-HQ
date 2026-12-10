// Point d'entrée autonome du lecteur de combat (prototype Kass'leek HQ).
// Monte uniquement <player> avec les plugins dont il a besoin, sans routeur du site,
// sans socket, sans appel à l'API leekwars.com : le catalogue du jeu (data/get-all)
// est servi à côté du build (gamedata.json) et le rapport arrive par postMessage, depuis
// l'origine ?origin= (liste fermée, lecteur.vue).
import '../polyfills'
import '../global.scss'
import { createApp, defineComponent, getCurrentInstance, h } from 'vue'
import type { Component } from 'vue'
import { Translation } from 'vue-i18n'
import { createRouter, createMemoryHistory } from 'vue-router'
import { i18n, normalizeComponentName } from '@/model/i18n'
import { LeekWars, loadGameData } from '@/model/leekwars'
import { store } from '@/model/store'
import { vuetify } from '@/model/vuetify'
import { emitter } from '@/model/emitter'
import { env } from '@/env'
import LeekImage from '@/component/leek-image.vue'
import TrophyIcon from '@/component/trophy-icon.vue'
import Avatar from '@/component/avatar.vue'
import LWLoader from '@/component/app/loader.vue'
import LWCheckbox from '@/component/ui/lw-checkbox.vue'
import LWRadio from '@/component/ui/lw-radio.vue'
import LWRadioGroup from '@/component/ui/lw-radio-group.vue'
import LWSwitch from '@/component/ui/lw-switch.vue'
import Lecteur from './lecteur.vue'

// Routeur factice : <router-link> du journal et useRouter() du lecteur en ont besoin,
// mais aucune page du site n'est chargée.
const router = createRouter({ history: createMemoryHistory(), routes: [{ path: '/:p(.*)*', component: { render: () => null } }] })

const app = createApp(Lecteur)
app.use(router)
app.use(i18n)
app.use(store)
app.use(vuetify)

// Résolution des clés i18n par composant, copiée de model/vue.ts.
const composer = i18n.global as unknown as { t: (...a: unknown[]) => string, te: (k: string) => boolean }
const tFn = composer.t.bind(composer)
const teFn = composer.te.bind(composer)
function resolveKey(vm: unknown, key: string): string {
	const raw = (vm as { $options?: { name?: string } } | undefined)?.$options?.name
	if (raw) { const k = normalizeComponentName(raw) + '.' + key; if (teFn(k)) return k }
	return key
}
const gp = app.config.globalProperties as Record<string, unknown>
gp.$t = function(this: unknown, key: string, ...args: unknown[]) { return tFn(resolveKey(this, key), ...args) }
gp.$te = function(this: unknown, key: string) { return teFn(resolveKey(this, key)) }
gp.$tc = function(this: unknown, key: string, choice?: number, values?: unknown) {
	const r = resolveKey(this, key)
	return choice === undefined ? tFn(r) : values === undefined ? tFn(r, choice) : tFn(r, values, choice)
}
const I18nTWrapper = defineComponent({
	name: 'i18n-t', inheritAttrs: false,
	setup(_p, { attrs, slots }) {
		const ns: string[] = []
		let cur = getCurrentInstance()?.parent
		while (cur) { const n = (cur.type as { name?: string }).name; if (n) ns.push(normalizeComponentName(n)); cur = cur.parent }
		return () => {
			const kp = attrs.keypath as string | undefined
			let a = attrs
			if (kp) for (const n of ns) { if (teFn(n + '.' + kp)) { a = { ...attrs, keypath: n + '.' + kp }; break } }
			return h(Translation as unknown as Component, { scope: 'global', ...a }, slots)
		}
	},
})
// eslint-disable-next-line @typescript-eslint/no-explicit-any
delete (app as any)._context.components['i18n-t']
app.component('i18n-t', I18nTWrapper)
app.config.globalProperties.env = env
app.mixin({ data() { return { LeekWars } } })
app.config.globalProperties.$filters = { number: LeekWars.formatNumber, date: LeekWars.formatDate, datetime: LeekWars.formatDateTime, time: LeekWars.formatTime, duration: LeekWars.formatDuration }
app.component('leek-image', LeekImage)
app.component('trophy-icon', TrophyIcon)
app.component('avatar', Avatar)
app.component('loader', LWLoader)
app.component('lw-switch', LWSwitch)
app.component('lw-checkbox', LWCheckbox)
app.component('lw-radio', LWRadio)
app.component('lw-radio-group', LWRadioGroup)

// Événements globaux que l'app du site relaie normalement (model/vue.ts).
window.addEventListener('keydown', e => emitter.emit('keydown', e))
window.addEventListener('keyup', e => emitter.emit('keyup', e))
window.addEventListener('resize', () => { emitter.emit('resize'); LeekWars.mobile = LeekWars.isMobile() })
LeekWars.mobile = LeekWars.isMobile()

// Corps des poireaux : SVG générés par le serveur de Leek Wars (absents du dépôt).
// Par défaut, servis par la même origine que le lecteur (cache tenu par HQ) ;
// ?svg=leekwars les demande directement à leekwars.com (qui répond avec CORS *).
LeekWars.SERVER = new URLSearchParams(location.search).get('svg') === 'leekwars'
	? 'https://leekwars.com/'
	: location.origin + import.meta.env.BASE_URL
// Avatars des éleveurs : contenu utilisateur hébergé par leekwars.com. Par défaut même
// origine (HQ peut les mettre en cache) avec repli sur l'avatar vide ; ?avatars=leekwars
// les charge directement depuis leekwars.com (simple <img>, pas besoin de CORS).
LeekWars.AVATAR = new URLSearchParams(location.search).get('avatars') === 'leekwars'
	? 'https://leekwars.com/'
	: location.origin + import.meta.env.BASE_URL
window.addEventListener('error', (event) => {
	const target = event.target
	if (!(target instanceof HTMLImageElement)) return
	const match = /\/(avatar|emblem)\/\d+\.png/.exec(target.src)
	if (match) target.src = import.meta.env.BASE_URL + (match[1] === 'avatar' ? 'image/no_avatar.png' : 'image/no_emblem.png')
}, true)

// Catalogue du jeu figé au build, servi à côté du lecteur : aucune requête à l'API.
fetch(import.meta.env.BASE_URL + 'gamedata.json')
	.then(r => r.json())
	.then(data => {
		(window as unknown as { __DATA__: unknown }).__DATA__ = data
		return loadGameData()
	})
	.then(() => app.mount('#lecteur'))
