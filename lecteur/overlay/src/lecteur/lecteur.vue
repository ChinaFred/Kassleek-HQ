<template>
	<div class="lecteur-root">
		<player v-if="fight" :key="fight.id" :fight="fight" :no-report="true" />
		<div v-else-if="error" class="message">{{ error }}</div>
		<div v-else class="message">En attente du rapport de combat…</div>
	</div>
</template>

<script setup lang="ts">
import { ref } from 'vue'
import Player from '@/component/player/player.vue'
import type { Fight } from '@/model/fight'

defineOptions({ name: 'Lecteur' })

const fight = ref<Fight | null>(null)
const error = ref<string | null>(null)

// Le rapport attendu est celui de l'API /fight/get/<id> (Fight avec .data).
function accept(report: unknown) {
	const f = report as Fight
	if (!f || typeof f !== 'object' || !f.data) {
		error.value = 'Rapport invalide (attendu : réponse de fight/get, avec data).'
		return
	}
	fight.value = f
}

const params = new URLSearchParams(location.search)
// Origine autorisée à envoyer un rapport par postMessage (l'app HQ).
const parentOrigin = params.get('origin')
const reportUrl = params.get('report')
if (reportUrl) {
	fetch(reportUrl, { credentials: 'omit' })
		.then(r => { if (!r.ok) throw new Error('HTTP ' + r.status); return r.json() })
		.then(accept)
		.catch(e => { error.value = 'Chargement du rapport impossible : ' + e.message })
} else {
	window.addEventListener('message', (event: MessageEvent) => {
		if (parentOrigin && event.origin !== parentOrigin) return
		const msg = event.data as { type?: string, fight?: unknown }
		if (msg && msg.type === 'kassleek:fight') accept(msg.fight)
	})
	// Signale que le lecteur attend son rapport : à la page parente (iframe de l'app web), sinon au canal
	// `KassleekHQ` de la WebView Android, qui remet alors le rapport par window.postMessage sur cette origine.
	if (window.parent !== window) window.parent.postMessage({ type: 'kassleek:ready' }, parentOrigin || '*')
	else (window as unknown as { KassleekHQ?: { postMessage(m: string): void } }).KassleekHQ?.postMessage('kassleek:ready')
}
</script>

<style>
.lecteur-root { width: 100vw; height: 100vh; }
.lecteur-root .message { padding: 20px; font-family: sans-serif; }
</style>
