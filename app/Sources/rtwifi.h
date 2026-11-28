// Thin C bridge to RT2870USBWirelessDriver's NDIS-style OIDs (IOConnectCallStructMethod, set = oid|0x800000).
#pragma once
#include <stdint.h>
typedef struct {
	char ssid[33];
	uint8_t bssid[6];
	int32_t rssi;       // dBm
	int32_t channel;
	int32_t secure;     // privacy bit
	int32_t rsn;        // has RSN (WPA2) IE
	int32_t wpa;        // has WPA1 IE
	int32_t rsnCCMP;    // RSN pairwise includes CCMP
	int32_t rsnPSK;     // RSN AKM includes PSK (2)
	int32_t wpaPSK;     // WPA1 AKM includes PSK
} rt_bss;
int rt_available(void);
int rt_scan(void);
int rt_list(rt_bss *out, int max);
int rt_connected(void);                    // 1 when media connected
int rt_current_ssid(char *out, int len);   // 0 on success
int rt_current_rssi(int32_t *rssi);        // 0 on success
// auth/enc: NDIS values (0/1 open, 4/4 WPA-PSK TKIP, 7/6 WPA2-PSK AES); psk NULL for open
int rt_connect(const char *ssid, const char *psk, int auth, int enc);
int rt_disconnect(void);
