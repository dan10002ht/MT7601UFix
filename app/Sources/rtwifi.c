#include "rtwifi.h"
#include <IOKit/IOKitLib.h>
#include <CommonCrypto/CommonKeyDerivation.h>
#include <string.h>
#include <stdlib.h>

static kern_return_t call(uint32_t oid, const void *in, size_t inLen, void *out, size_t *outLen) {
	io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("RT2870USBWirelessDriver"));
	if (!s) return KERN_FAILURE;
	io_connect_t c = 0;
	kern_return_t kr = IOServiceOpen(s, mach_task_self(), 0, &c);
	IOObjectRelease(s);
	if (kr) return kr;
	kr = IOConnectCallStructMethod(c, oid, in, inLen, out, outLen);
	IOServiceClose(c);
	return kr;
}
static kern_return_t set(uint32_t oid, const void *buf, size_t len) {
	uint8_t out[0x400]; size_t ol = sizeof out;
	return call(oid | 0x800000, buf, len, out, &ol);
}
static kern_return_t set32(uint32_t oid, uint32_t v) { return set(oid, &v, 4); }

int rt_available(void) {
	io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("RT2870USBWirelessDriver"));
	if (!s) return 0;
	IOObjectRelease(s);
	return 1;
}

int rt_scan(void) { uint8_t b[8] = {0}; size_t ol = 4; return call(0x0D81011A, b, 4, b, &ol); }

static int has_suite(const uint8_t *p, const uint8_t *end, int count, const uint8_t oui[3], uint8_t type) {
	for (int i = 0; i < count && p + 4 <= end; i++, p += 4)
		if (!memcmp(p, oui, 3) && p[3] == type) return 1;
	return 0;
}

int rt_list(rt_bss *out, int max) {
	static uint8_t b[0x4000];
	memset(b, 0, sizeof b);
	size_t ol = 0x1000;
	if (call(0x0D010217, b, 0x1000, b, &ol)) return -1;
	uint32_t n = *(uint32_t *)b; uint8_t *p = b + 4, *bufEnd = b + (ol > 4 ? ol : 0x1000);
	int k = 0;
	static const uint8_t ieee[3] = {0x00, 0x0f, 0xac}, ms[3] = {0x00, 0x50, 0xf2};
	for (uint32_t i = 0; i < n && k < max && p + 120 <= bufEnd; i++) {
		uint32_t L = *(uint32_t *)p;
		if (L < 120 || p + L > bufEnd) break;
		rt_bss *e = &out[k]; memset(e, 0, sizeof *e);
		uint32_t sl = *(uint32_t *)(p + 12); if (sl > 32) sl = 32;
		memcpy(e->ssid, p + 16, sl);
		memcpy(e->bssid, p + 4, 6);
		e->rssi = *(int32_t *)(p + 52);
		uint32_t khz = *(uint32_t *)(p + 72);
		e->channel = khz >= 2412000 && khz <= 2472000 ? (int)(khz - 2407000) / 5000 : khz == 2484000 ? 14 : 0;
		e->secure = *(uint32_t *)(p + 48) != 0;
		uint32_t iel = *(uint32_t *)(p + 112);
		uint8_t *ie = p + 116 + 12, *end = p + 116 + iel;
		if (end > p + L) end = p + L;
		while (ie + 2 <= end && ie + 2 + ie[1] <= end) {
			uint8_t id = ie[0], ln = ie[1]; const uint8_t *d = ie + 2, *de = ie + 2 + ln;
			if (id == 48 && ln >= 8) {           // RSN: ver(2) group(4) pcount(2) pairwise... akmcount(2) akm...
				e->rsn = 1;
				const uint8_t *q = d + 6; int pc = q + 2 <= de ? q[0] | q[1] << 8 : 0; q += 2;
				e->rsnCCMP = has_suite(q, de, pc, ieee, 4); q += 4 * pc;
				int ac = q + 2 <= de ? q[0] | q[1] << 8 : 0; q += 2;
				e->rsnPSK = has_suite(q, de, ac, ieee, 2);
			} else if (id == 221 && ln >= 10 && !memcmp(d, ms, 3) && d[3] == 1) {
				e->wpa = 1;
				const uint8_t *q = d + 10; int pc = q + 2 <= de ? q[0] | q[1] << 8 : 0; q += 2 + 4 * pc;
				int ac = q + 2 <= de ? q[0] | q[1] << 8 : 0; q += 2;
				e->wpaPSK = has_suite(q, de, ac, ms, 2);
			}
			ie += 2 + ln;
		}
		if (e->ssid[0]) k++;
		p += L;
	}
	return k;
}

int rt_connected(void) {
	uint8_t b[64] = {0}; size_t ol = 64;
	if (call(0x00010114, b, 64, b, &ol)) return 0;
	return *(uint32_t *)b == 0;   // NdisMediaStateConnected
}

int rt_current_ssid(char *out, int len) {
	uint8_t b[64] = {0}; size_t ol = 64;
	if (call(0x0D010102, b, 64, b, &ol)) return -1;
	uint32_t sl = *(uint32_t *)b; if (sl > 32) sl = 32;
	if ((int)sl >= len) sl = (uint32_t)len - 1;
	memcpy(out, b + 4, sl); out[sl] = 0;
	return 0;
}

int rt_current_rssi(int32_t *rssi) {
	uint8_t b[64] = {0}; size_t ol = 64;
	if (call(0x0D010206, b, 64, b, &ol)) return -1;
	*rssi = *(int32_t *)b;
	return 0;
}

int rt_connect(const char *ssid, const char *psk, int auth, int enc) {
	size_t sl = strlen(ssid); if (sl > 32) return -1;
	kern_return_t kr = set32(0x0D010108, 1);                 // infrastructure
	if (!kr) kr = set32(0x0D010118, (uint32_t)auth);
	if (!kr) kr = set32(0x0D01011B, (uint32_t)enc);
	if (!kr && psk) {
		// 0x68-byte key block (as built by Wifi-Utility): Length, KeyIndex=0x80000000, KeyLength=32, PMK at +0x20
		uint8_t key[0x68] = {0}; uint32_t hdr[3] = {0x68, 0x80000000u, 0x20}; memcpy(key, hdr, sizeof hdr);
		if (CCKeyDerivationPBKDF(kCCPBKDF2, psk, strlen(psk), (const uint8_t *)ssid, sl, kCCPRFHmacAlgSHA1, 4096, key + 0x20, 32)) return -2;
		kr = set(0x0DF101F3, key, sizeof key);
		memset(key, 0, sizeof key);
	}
	if (kr) return (int)kr;
	struct { uint32_t len; char s[32]; } ss = { (uint32_t)sl, {0} }; memcpy(ss.s, ssid, sl);
	return (int)set(0x0D010102, &ss, sizeof ss);
}

int rt_disconnect(void) { uint32_t z = 0; return (int)set(0x0D010115, &z, 4); }
