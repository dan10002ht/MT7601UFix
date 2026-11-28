//
//  MT7601UFix — runtime fixes for MediaTek's RT2870USBWirelessDriver 5.0.1 (x86_64) with MT7601U dongles.
//
//  The kext attaches as an IOService client of RT2870USBWirelessDriver and, once per second, repairs
//  three problems in that driver's state. All offsets come from the disassembly of that exact binary;
//  before touching anything the kext checks the driver's code bytes and does nothing on a mismatch.
//
//    1. BuildChannelList() only builds the 5 GHz list, so on the 2.4 GHz-only MT7601U the scan list is
//       empty and every scan ends immediately.
//    2. MT_TX0_RF_GAIN_ATTEN (MAC 0x13a8) is programmed as 0x6969 instead of 0x6900 (Linux mt7601u),
//       and nothing useful is radiated.
//    3. ED-CCA (energy detect): when the 2.4 GHz band is busy >85% of the time the driver switches the
//       PA off and stops starting data bulk-outs, and never recovers. Linux never enables ED-CCA.
//
//  Read-only status is published as registry properties (ioreg -l -c MT7601UFix).
//
#include <IOKit/IOService.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/IOLib.h>
#include <libkern/c++/OSNumber.h>
#include <libkern/c++/OSString.h>

namespace {

// ---- RT2870USBWirelessDriver 5.0.1 (x86_64) layout --------------------------------------------------

// Code (static addresses in the kext binary; all in __text, so one slide)
constexpr uint64_t kD1 = 0x9d2c6;        // ~RT2870USBWirelessDriver() (D1), vtable slot 0
constexpr uint64_t kMacRead = 0x56bb8;   // RT2870USBWirelessDriver::RTUSBReadMACRegister(pAd, u16, u32*)
constexpr uint64_t kMacWrite = 0x56d48;  // RT2870USBWirelessDriver::RTUSBWriteMACRegister(pAd, u16, u32)
const uint8_t kD1Head[8]        = {0x55, 0x48, 0x89, 0xe5, 0x5d, 0xe9, 0x00, 0x00};  // checked with mask below
const uint8_t kD1Mask[8]        = {0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00, 0x00};
const uint8_t kMacReadHead[16]  = {0x55,0x48,0x89,0xe5,0x48,0x83,0xec,0x10,0x89,0xd0,0x48,0x89,0x0c,0x24,0xc7,0x44};
const uint8_t kMacWriteHead[16] = {0x55,0x48,0x89,0xe5,0x41,0x57,0x41,0x56,0x41,0x54,0x53,0x48,0x83,0xec,0x10,0x89};

// Driver object fields (the driver object is also its adapter, "pAd")
constexpr size_t kRunFlag       = 0x856;     // u8, 1 once the device is up
constexpr size_t kEdccaEnable   = 0xaca2;    // u8, CommonCfg ED-CCA enable, set to 1 by UserCfgInit
constexpr size_t kMasterTable   = 0x2affaa;  // per-channel CHANNEL_TX_POWER table, 12-byte entries, ch1..14 first
constexpr size_t kChannelList   = 0x2b026e;  // ChannelList[], same 12-byte entries
constexpr size_t kChannelNum    = 0x2b06fa;  // u8 ChannelListNum
constexpr size_t kEdBlocked     = 0x2b407b;  // u8, set by MlmePeriodicExec when ED-CCA blocks TX
constexpr size_t kSavedTxPin    = 0x2b4094;  // u32, TX_PIN_CFG saved before the PA was switched off
constexpr size_t kEntry = 12;

// MAC registers
constexpr uint16_t MT_TX_PIN_CFG = 0x1328, MT_TXOP_CTRL_CFG = 0x1340, MT_TX0_RF_GAIN_ATTEN = 0x13a8;
constexpr uint32_t TXOP_ED_CCA_EN = 1u << 20;

}  // namespace

class MT7601UFix : public IOService {
	OSDeclareDefaultStructors(MT7601UFix)

	IOService *drv {nullptr};
	IOWorkLoop *wl {nullptr};
	IOTimerEventSource *timer {nullptr};
	int (*macRead)(void *, void *, uint16_t, uint32_t *) {nullptr};
	int (*macWrite)(void *, void *, uint16_t, uint32_t) {nullptr};
	bool verified {false};
	uint32_t chFixes {0}, edFixes {0}, paFixes {0}, attenFixes {0};

	uint8_t *base() { return reinterpret_cast<uint8_t *>(drv); }
	template <typename T> T rd(size_t off) { T v; memcpy(&v, base() + off, sizeof(T)); return v; }
	bool mac(uint16_t a, uint32_t *v) { return macRead(drv, drv, a, v) == 0; }
	void macW(uint16_t a, uint32_t v) { macWrite(drv, drv, a, v); }
	void num(const char *k, uint64_t v) { if (auto n = OSNumber::withNumber(v, 32)) { setProperty(k, n); n->release(); } }

	bool verifyDriver();
	void fixChannelList();
	void fixTx();
	void tick();
	static void onTimer(OSObject *o, IOTimerEventSource *) { static_cast<MT7601UFix *>(o)->tick(); }

public:
	bool start(IOService *provider) override;
	void stop(IOService *provider) override;
};

OSDefineMetaClassAndStructors(MT7601UFix, IOService)

static bool maskedEqual(const uint8_t *p, const uint8_t *want, const uint8_t *mask, size_t n) {
	for (size_t i = 0; i < n; i++) if ((p[i] & mask[i]) != (want[i] & mask[i])) return false;
	return true;
}

bool MT7601UFix::verifyDriver() {
	uintptr_t slot0 = (*reinterpret_cast<uintptr_t **>(drv))[0];
	uintptr_t slide = slot0 - kD1;
	auto d1 = reinterpret_cast<const uint8_t *>(slot0);
	auto r = reinterpret_cast<const uint8_t *>(slide + kMacRead), w = reinterpret_cast<const uint8_t *>(slide + kMacWrite);
	if (!maskedEqual(d1, kD1Head, kD1Mask, sizeof kD1Head) || memcmp(r, kMacReadHead, 16) || memcmp(w, kMacWriteHead, 16))
		return false;
	// data layout sanity: master channel table starts with channels 1..13
	for (int i = 0; i < 13; i++)
		if (rd<uint8_t>(kMasterTable + (size_t)i * kEntry) != i + 1) return false;
	macRead = reinterpret_cast<decltype(macRead)>(slide + kMacRead);
	macWrite = reinterpret_cast<decltype(macWrite)>(slide + kMacWrite);
	return true;
}

bool MT7601UFix::start(IOService *provider) {
	if (!IOService::start(provider)) return false;
	if (!provider->metaCast("RT2870USBWirelessDriver")) return false;
	drv = provider;
	verified = verifyDriver();
	setProperty("DriverSupported", verified);
	if (!verified) {
		IOLog("MT7601UFix: RT2870USBWirelessDriver is not version 5.0.1 (x86_64), doing nothing\n");
		return false;
	}
	wl = IOWorkLoop::workLoop();
	if (!wl) return false;
	timer = IOTimerEventSource::timerEventSource(this, &MT7601UFix::onTimer);
	if (!timer || wl->addEventSource(timer) != kIOReturnSuccess) return false;
	timer->setTimeoutMS(500);
	IOLog("MT7601UFix: attached to RT2870USBWirelessDriver 5.0.1\n");
	registerService();
	return true;
}

void MT7601UFix::tick() {
	fixChannelList();
	fixTx();
	num("ChannelListFixes", chFixes);
	num("EdccaDisabled", edFixes);
	num("TxBlockCleared", paFixes);
	num("RfGainAttenFixes", attenFixes);
	num("ChannelListNum", rd<uint8_t>(kChannelNum));
	timer->setTimeoutMS(1000);
}

// Fill channels 1-13 the way BuildChannelList fills 5 GHz entries: copy the 12-byte entries from the
// per-channel master table into ChannelList and set ChannelListNum.
void MT7601UFix::fixChannelList() {
	if (rd<uint8_t>(kChannelNum) != 0) return;
	for (int i = 0; i < 13; i++)
		if (rd<uint8_t>(kMasterTable + (size_t)i * kEntry) != i + 1) return;
	for (size_t i = 0; i < 13; i++)
		memcpy(base() + kChannelList + i * kEntry, base() + kMasterTable + i * kEntry, kEntry);
	base()[kChannelNum] = 13;
	chFixes++;
	IOLog("MT7601UFix: 2.4 GHz channel list was empty, filled channels 1-13\n");
}

// ED-CCA: MlmePeriodicExec reads the ED busy timer (MAC 0x1140); above 85% busy it sets kEdBlocked,
// saves TX_PIN_CFG and clears its PA_PE bits. With kEdBlocked set RTUSBKickBulkOut never starts a data
// bulk-out, so DHCP and all other data frames stay in the software queue.
void MT7601UFix::fixTx() {
	if (base()[kEdccaEnable]) { base()[kEdccaEnable] = 0; edFixes++; IOLog("MT7601UFix: ED-CCA disabled\n"); }
	if (!rd<uint8_t>(kRunFlag)) return;
	uint32_t v;
	if (mac(MT_TXOP_CTRL_CFG, &v) && (v & TXOP_ED_CCA_EN)) macW(MT_TXOP_CTRL_CFG, v & ~TXOP_ED_CCA_EN);
	if (base()[kEdBlocked]) {
		if (mac(MT_TX_PIN_CFG, &v) && !(v & 0xf)) {
			uint32_t pa = rd<uint32_t>(kSavedTxPin) & 0xf;
			macW(MT_TX_PIN_CFG, v | (pa ? pa : 0xf));
		}
		base()[kEdBlocked] = 0;
		paFixes++;
		IOLog("MT7601UFix: ED-CCA TX block cleared, PA re-enabled\n");
	}
	if (mac(MT_TX0_RF_GAIN_ATTEN, &v) && v == 0x00006969) {
		macW(MT_TX0_RF_GAIN_ATTEN, 0x00006900);
		attenFixes++;
		IOLog("MT7601UFix: TX0_RF_GAIN_ATTEN 0x6969 -> 0x6900\n");
	}
}

void MT7601UFix::stop(IOService *provider) {
	if (timer) { timer->cancelTimeout(); if (wl) wl->removeEventSource(timer); timer->release(); timer = nullptr; }
	if (wl) { wl->release(); wl = nullptr; }
	drv = nullptr;
	IOService::stop(provider);
}
