#include "VideoDriverPrivate.h"
#include "VideoDriverPrototypes.h"
#include "CursorContract.h"
#include "DriverQDCalls.h"
#include "ModeContract.h"
#include "QemuVga.h"

/* Depth mode <-> bits-per-pixel mapping.
 *
 * When QEMU advertises the packed low-bpp feature (GLOBAL.lowDepthAvail)
 * we expose the full classic Mac ladder: B&W, 4, 16, 256, thousands and
 * millions of colors (kDepthMode1..6). On an older QEMU without the
 * feature we keep the historical 3-mode mapping (8/15/32) so saved depth
 * modes keep meaning what they used to. */

UInt8 DepthToDepthMode(UInt8 depth)
{
	return (UInt8)QemuVgaDepthToDepthMode(GLOBAL.lowDepthAvail,
											 depth, kDepthMode1);
}

UInt8 DepthModeToDepth(UInt8 mode)
{
	return (UInt8)QemuVgaDepthModeToDepth(GLOBAL.lowDepthAvail,
											 mode, kDepthMode1);
}

UInt8 MaxDepthMode(void)
{
	if (GLOBAL.lowDepthAvail)
		return kDepthMode6;
	return kDepthMode3;
}

/************************ Color Table Stuff ****************************/

static OSStatus
GraphicsCoreDoSetEntries(VDSetEntryRecord *entryRecord, Boolean directDevice, UInt32 start, UInt32 stop, Boolean useValue)
{
	UInt32 i;
	
	CHECK_OPEN( controlErr );
	if (GLOBAL.depth > 8)
		return controlErr;
	if (NULL == entryRecord->csTable)
		return controlErr;
	
	/* Note that stop value is included in the range */
	for(i=start;i<=stop;i++) {
		UInt32	colorIndex = useValue ? entryRecord->csTable[i].value : i;
		QemuVga_SetColorEntry(colorIndex, &entryRecord->csTable[i].rgb);
	}
	
	return noErr;
}

OSStatus
GraphicsCoreSetEntries(VDSetEntryRecord *entryRecord)
{
	Boolean useValue	= (entryRecord->csStart < 0);
	UInt32	start		= useValue ? 0UL : (UInt32)entryRecord->csStart;
	UInt32	stop		= start + entryRecord->csCount;

	Trace(GraphicsCoreSetEntries);

	return GraphicsCoreDoSetEntries(entryRecord, false, start, stop, useValue);
}
						
OSStatus
GraphicsCoreDirectSetEntries(VDSetEntryRecord *entryRecord)
{
	Boolean useValue	= (entryRecord->csStart < 0);
	UInt32	start		= useValue ? 0 : entryRecord->csStart;
	UInt32	stop		= start + entryRecord->csCount;

	Trace(GraphicsCoreDirectSetEntries);
	
	return GraphicsCoreDoSetEntries(entryRecord, true, start, stop, useValue);
}

OSStatus
GraphicsCoreGetEntries(VDSetEntryRecord *entryRecord)
{
	Boolean useValue	= (entryRecord->csStart < 0);
	UInt32	start		= useValue ? 0UL : (UInt32)entryRecord->csStart;
	UInt32	stop		= start + entryRecord->csCount;
	UInt32	i;
	
	Trace(GraphicsCoreGetEntries);

	if (GLOBAL.depth > 8)
		return controlErr;
	for(i=start;i<=stop;i++) {
		UInt32	colorIndex = useValue ? entryRecord->csTable[i].value : i;
		QemuVga_GetColorEntry(colorIndex, &entryRecord->csTable[i].rgb);
	}

	return noErr;
}

/************************ Gamma ****************************/

OSStatus
GraphicsCoreSetGamma(VDGammaRecord *gammaRec)
{
	CHECK_OPEN( controlErr );
	if (gammaRec == NULL || gammaRec->csGTable == NULL)
		return paramErr;

	Trace(GraphicsCoreSetGamma);
	return QemuVga_SetGamma((const GammaTbl *)gammaRec->csGTable);
}

OSStatus
GraphicsCoreGetGammaInfoList(VDGetGammaListRec *gammaList)
{
	Trace(GraphicsCoreGammaInfoList);

	return statusErr;
}

OSStatus
GraphicsCoreRetrieveGammaTable(VDRetrieveGammaRec *gammaRec)
{
	Trace(GraphicsCoreRetrieveGammaTable);

	return statusErr;
}

OSStatus
GraphicsCoreGetGamma(VDGammaRecord *gammaRecord)
{
	CHECK_OPEN( statusErr );
	if (gammaRecord == NULL)
		return paramErr;
	gammaRecord->csGTable = NULL;
	if (!GLOBAL.gammaLUTAvail)
		return statusErr;

	Trace(GraphicsCoreGetGamma);

	/* Returning noErr with NULL made clients dereference low memory. Return
	 * the driver's normalized, persistent copy of the active table. */
	gammaRecord->csGTable = (Ptr)QemuVga_GetGamma();

	return noErr;
}


/************************ Gray pages ****************************/
			
OSStatus
GraphicsCoreGrayPage(VDPageInfo *pageInfo)
{
	UInt32 pageCount;

	CHECK_OPEN( controlErr );
		
	Trace(GraphicsCoreGrayPage);

	QemuVga_GetModePages(GLOBAL.curMode, GLOBAL.depth, NULL, &pageCount);
	if (pageInfo->csPage >= pageCount)
		return paramErr;
	
	/* XXX Make it gray ! */
	return noErr;
}
			
OSStatus
GraphicsCoreSetGray(VDGrayRecord *grayRecord)
{
	CHECK_OPEN( controlErr );
	
	Trace(GraphicsCoreSetGray);

	GLOBAL.qdLuminanceMapping	= grayRecord->csMode;
	return noErr;
}


OSStatus
GraphicsCoreGetPages(VDPageInfo *pageInfo)
{
	UInt32 pageCount, depth;
	OSStatus err;

	CHECK_OPEN( statusErr );

	Trace(GraphicsCoreGetPages);

	depth = DepthModeToDepth(pageInfo->csMode);
	if (depth == 0)
		return paramErr;
	err = QemuVga_GetModePages(GLOBAL.curMode, depth, NULL, &pageCount);
	if (err != noErr)
		return err;
	pageInfo->csPage = pageCount;

	return noErr;
}

			
OSStatus
GraphicsCoreGetGray(VDGrayRecord *grayRecord)
{
	CHECK_OPEN( statusErr );
		
	Trace(GraphicsCoreGetGray);
		
	grayRecord->csMode = (GLOBAL.qdLuminanceMapping);
	
	return noErr;
}

/************************ Hardware Cursor ****************************/

OSStatus
GraphicsCoreSupportsHardwareCursor(VDSupportsHardwareCursorRec *hwCursRec)
{
	CHECK_OPEN( statusErr );
		
	Trace(GraphicsCoreSupportsHardwareCursor);

	hwCursRec->csReserved1 = 0;
	hwCursRec->csReserved2 = 0;

	hwCursRec->csSupportsHardwareCursor = GLOBAL.hardwareCursorAvail;

	return noErr;
}

OSStatus
GraphicsCoreSetHardwareCursor(VDSetHardwareCursorRec *setHwCursRec)
{
	HardwareCursorDescriptorRec descriptor;
	HardwareCursorInfoRec info;
	CTabPtr colorTable;

	CHECK_OPEN( controlErr );
	Trace(GraphicsCoreSetHardwareCursor);

	if (!GLOBAL.hardwareCursorAvail || setHwCursRec->csCursorRef == NULL)
		return controlErr;

	BlockZero(&descriptor, sizeof(descriptor));
	BlockZero(&info, sizeof(info));
	BlockZero(GLOBAL.cursorPixels, sizeof(GLOBAL.cursorPixels));
	BlockZero(GLOBAL.cursorColorMap, sizeof(GLOBAL.cursorColorMap));

	/* Mac OS 9's VideoServicesLib requires an explicit color-encoding table
	 * and ColorTable output buffer (passing numColors=0 is rejected on every
	 * cursor). Transparent pixels use 0x00000000; inverting cursors (e.g.
	 * XOR I-beam) are intentionally declined so QuickDraw draws them in
	 * software, because QEMUCursor alpha-over compositing cannot XOR. */
	QemuVgaCursorInitEncodings((uint32_t *)GLOBAL.cursorEncodings);
	colorTable = (CTabPtr)GLOBAL.cursorColorMap;
	colorTable->ctSize = QEMU_VGA_CURSOR_MAX_COLORS - 1;

	descriptor.majorVersion = kHardwareCursorDescriptorMajorVersion;
	descriptor.minorVersion = kHardwareCursorDescriptorMinorVersion;
	descriptor.height = QEMU_EXT_CURSOR_HEIGHT;
	descriptor.width = QEMU_EXT_CURSOR_WIDTH;
	descriptor.bitDepth = 32;
	descriptor.maskBitDepth = 0;
	descriptor.numColors = QEMU_VGA_CURSOR_MAX_COLORS;
	descriptor.colorEncodings = GLOBAL.cursorEncodings;
	descriptor.flags = 0;
	descriptor.supportedSpecialEncodings = kTransparentEncodedPixel;
	descriptor.specialEncodings[kTransparentEncoding] =
		QEMU_VGA_CURSOR_TRANSPARENT;

	info.majorVersion = kHardwareCursorInfoMajorVersion;
	info.minorVersion = kHardwareCursorInfoMinorVersion;
	info.cursorHeight = QEMU_EXT_CURSOR_HEIGHT;
	info.cursorWidth = QEMU_EXT_CURSOR_WIDTH;
	info.colorMap = colorTable;
	info.hardwareCursor = (Ptr)GLOBAL.cursorPixels;

	if (!VSLPrepareCursorForHardwareCursor(setHwCursRec->csCursorRef,
										 &descriptor, &info) ||
		!QemuVgaCursorDecodeAndRepack((uint32_t *)GLOBAL.cursorPixels,
									  info.cursorWidth, info.cursorHeight,
									  QEMU_EXT_CURSOR_WIDTH,
									  QEMU_EXT_CURSOR_HEIGHT,
									  GLOBAL.cursorColorMap)) {
		if (GLOBAL.cursorVisible) {
			GLOBAL.cursorVisible = false;
			QemuVga_DrawCursor(GLOBAL.cursorX, GLOBAL.cursorY, false);
		}
		GLOBAL.cursorSet = false;
		return controlErr;
	}

	QemuVga_SetCursor(GLOBAL.cursorPixels);
	GLOBAL.cursorSet = true;
	return noErr;
}

OSStatus
GraphicsCoreDrawHardwareCursor(VDDrawHardwareCursorRec *drawHwCursRec)
{
	CHECK_OPEN( controlErr );
	Trace(GraphicsCoreDrawHardwareCursor);

	if (!GLOBAL.hardwareCursorAvail || !GLOBAL.cursorSet)
		return controlErr;

	GLOBAL.cursorX = drawHwCursRec->csCursorX;
	GLOBAL.cursorY = drawHwCursRec->csCursorY;
	GLOBAL.cursorVisible = drawHwCursRec->csCursorVisible != 0;
	QemuVga_DrawCursor(GLOBAL.cursorX, GLOBAL.cursorY, GLOBAL.cursorVisible);
	return noErr;
}

OSStatus
GraphicsCoreGetHardwareCursorDrawState(VDHardwareCursorDrawStateRec *hwCursDStateRec)
{
	CHECK_OPEN( statusErr );
	Trace(GraphicsCoreGetHardwareCursorDrawState);

	if (!GLOBAL.hardwareCursorAvail)
		return statusErr;

	hwCursDStateRec->csCursorX = GLOBAL.cursorX;
	hwCursDStateRec->csCursorY = GLOBAL.cursorY;
	hwCursDStateRec->csCursorVisible = GLOBAL.cursorVisible;
	hwCursDStateRec->csCursorSet = GLOBAL.cursorSet;
	hwCursDStateRec->csReserved1 = 0;
	hwCursDStateRec->csReserved2 = 0;
	return noErr;
}

/************************ Misc ****************************/

OSStatus
GraphicsCoreSetInterrupt(VDFlagRecord *flagRecord)
{
	CHECK_OPEN( controlErr );

	Trace(GraphicsCoreSetInterrupt);

	if (!flagRecord->csMode)
	    QemuVga_EnableInterrupts();
	else
	    QemuVga_DisableInterrupts();

	return noErr;
}

OSStatus
GraphicsCoreGetInterrupt(VDFlagRecord *flagRecord)
{
	Trace(GraphicsCoreGetInterrupt);

	CHECK_OPEN( statusErr );
		
	flagRecord->csMode = !GLOBAL.qdInterruptsEnable;
	return noErr;
}

OSStatus
GraphicsCoreSetSync(VDSyncInfoRec *syncInfo)
{
	UInt8 sync, mask;

	Trace(GraphicsCoreSetSync);

	CHECK_OPEN( controlErr );

	sync = syncInfo->csMode;
	mask = syncInfo->csFlags;	

	/* Unblank shortcut */
	if (sync == 0 && mask == 0) {
		sync = 0;
		mask = kDPMSSyncMask;
	}
	/* Blank shortcut */
	if (sync == 0xff && mask == 0xff) {
		sync = 0x7;
		mask = kDPMSSyncMask;
	}
	
	lprintf("SetSync req: sync=%x mask=%x\n", sync, mask);
	
	/* Only care about the DPMS mode */
	if ((mask & kDPMSSyncMask) == 0)
		return noErr;
	
	/* If any sync is disabled, blank */
	if (sync & kDPMSSyncMask)
		QemuVga_Blank(true);
	else
		QemuVga_Blank(false);

	return noErr;
}

OSStatus
GraphicsCoreGetSync(VDSyncInfoRec *syncInfo)
{
	Trace(GraphicsCoreGetSync);

	if (syncInfo->csMode == 0xff) {
		/* Return HW caps */
		syncInfo->csMode = (1 << kDisableHorizontalSyncBit) |
						   (1 << kDisableVerticalSyncBit) |
						   (1 << kDisableCompositeSyncBit) |
						   (1 << kNoSeparateSyncControlBit);
	} else if (syncInfo->csMode == 0x00){
		syncInfo->csMode = GLOBAL.blanked ? kDPMSSyncMask : 0;
	} else
		return statusErr;

	syncInfo->csFlags = 0;

	return noErr;
}

OSStatus
GraphicsCoreSetPowerState(VDPowerStateRec *powerStateRec)
{
	Trace(GraphicsCoreSetPowerState);

	return paramErr;
}

OSStatus
GraphicsCoreGetPowerState(VDPowerStateRec *powerStateRec)
{
	Trace(GraphicsCoreGetPowerState);

	return paramErr;
}
		
OSStatus
GraphicsCoreSetPreferredConfiguration(VDSwitchInfoRec *switchInfo)
{
	Trace(GraphicsCoreSetPreferredConfiguration);

	CHECK_OPEN( controlErr );
	
	return noErr;
}


OSStatus
GraphicsCoreGetPreferredConfiguration(VDSwitchInfoRec *switchInfo)
{
	Trace(GraphicsCoreGetPreferredConfiguration);

	CHECK_OPEN( statusErr );

	/* While a host window resize is pending, report the retargeted dynamic
	 * mode as our preferred configuration so the Display Manager's re-probe
	 * (triggered by the VSL connect service) lands on it. */
	if (GLOBAL.hostPendingMode != 0) {
		switchInfo->csMode		= DepthToDepthMode(GLOBAL.depth);
		switchInfo->csData		= GLOBAL.hostPendingMode;
		switchInfo->csPage		= 0;
		switchInfo->csBaseAddr	= FB_START;
		return noErr;
	}

	switchInfo->csMode 	 	= DepthToDepthMode(GLOBAL.bootDepth);
	switchInfo->csData		= GLOBAL.bootMode + 1; /* Modes are 1 based */
	switchInfo->csPage		= 0;
	switchInfo->csBaseAddr	= FB_START;

	return noErr;
}

// ?***************** Misc status calls *********************/

OSStatus
GraphicsCoreGetBaseAddress(VDPageInfo *pageInfo)
{
	UInt32 pageCount, pageSize;

	Trace(GraphicsCoreGetBaseAddress);

	CHECK_OPEN( statusErr );

	QemuVga_GetModePages(GLOBAL.curMode, GLOBAL.depth, &pageSize, &pageCount);
	if (pageInfo->csPage >= pageCount)
		return paramErr;
		
	pageInfo->csBaseAddr = FB_START + pageInfo->csPage * pageSize;

	return noErr;
}
			
OSStatus
GraphicsCoreGetConnection(VDDisplayConnectInfoRec *connectInfo)
{
	Trace(GraphicsCoreGetConnection);

	CHECK_OPEN( statusErr );

	if (!GLOBAL.hasTimer && GLOBAL.hostResizeIRQAvail) {
		connectInfo->csDisplayType			= kVGAConnect;
		connectInfo->csConnectTaggedType	= 0;
		connectInfo->csConnectTaggedData	= GLOBAL.edidSeq;
		connectInfo->csConnectFlags		=
			(1 << kAllModesValid) | (1 << kAllModesSafe) |
			(1 << kHasDirectConnection) |
			(1 << kReportsDDCConnection) | (1 << kHasDDCConnection) |
			(1 << kReportsHotPlugging);
		connectInfo->csDisplayComponent		= 0;
		return noErr;
	}
		
	connectInfo->csDisplayType			= kVGAConnect;
	connectInfo->csConnectTaggedType	= 0;
	connectInfo->csConnectTaggedData	= 0;

	connectInfo->csConnectFlags		=
		(1 << kTaggingInfoNonStandard) | (1 << kUncertainConnection);

	/* Host-resize: we report connection changes through the VSL connect
	 * service so the Display Manager re-probes us when the QEMU window is
	 * resized (the same path used for real monitor hot-plugging). */
	if (GLOBAL.hostResizeAvail)
		connectInfo->csConnectFlags |= (1 << kReportsHotPlugging);

	connectInfo->csDisplayComponent		= 0;
	
	return noErr;
}

OSStatus
GraphicsCoreGetDDCBlock(VDDDCBlockRec *ddcRec)
{
	UInt32 modeIdx, w = 1024, h = 768;
	UInt32 hblank = 160, hfront = 48, hsync = 32;
	UInt32 vblank, vfront = 3, vsync = 4;
	UInt32 pclk_10khz, xmm, ymm, sum = 0;
	UInt8 *edid, *d;
	UInt32 i;
	static const UInt8 baseHeader[35] = {
		0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00,
		0x45, 0xb5, 0x11, 0x01, 0x01, 0x00, 0x00, 0x00,
		0x01, 0x10, 0x01, 0x03, 0x80, 0x20, 0x18, 0x78,
		0x0a, 0xee, 0x91, 0xa3, 0x54, 0x4c, 0x99, 0x26,
		0x0f, 0x50, 0x54
	};

	Trace(GraphicsCoreGetDDCBlock);

	CHECK_OPEN( statusErr );
	if (GLOBAL.hasTimer || !GLOBAL.hostResizeIRQAvail)
		return statusErr;
	if (ddcRec == NULL || ddcRec->ddcBlockNumber != 1 ||
	    ddcRec->ddcBlockType != kDDCBlockTypeEDID)
		return paramErr;

	modeIdx = GLOBAL.hostPendingMode != 0 ? (GLOBAL.hostPendingMode - 1) : GLOBAL.curMode;
	QemuVga_GetModeInfo(modeIdx, &w, &h);

	edid = (UInt8 *)ddcRec->ddcBlockData;
	BlockZero(edid, 128);
	for (i = 0; i < 35; i++)
		edid[i] = baseHeader[i];

	edid[10] = (UInt8)(((w >> 3) ^ GLOBAL.edidSeq) & 0xff);
	edid[11] = (UInt8)(((h >> 3) ^ (GLOBAL.edidSeq >> 8)) & 0xff);
	edid[12] = (UInt8)(GLOBAL.edidSeq & 0xff);
	edid[13] = (UInt8)((GLOBAL.edidSeq >> 8) & 0xff);
	for (i = 38; i < 54; i += 2) {
		edid[i] = 0x01;
		edid[i + 1] = 0x01;
	}

	vblank = (h / 32) > 23 ? (h / 32) : 23;
	pclk_10khz = (60u * (w + hblank) * (h + vblank)) / 10000u;
	xmm = (w * 254u + 450u) / 900u;
	ymm = (h * 254u + 450u) / 900u;
	d = &edid[54];
	d[0] = (UInt8)(pclk_10khz & 0xff);
	d[1] = (UInt8)((pclk_10khz >> 8) & 0xff);
	d[2] = (UInt8)(w & 0xff);
	d[3] = (UInt8)(hblank & 0xff);
	d[4] = (UInt8)(((w & 0xf00) >> 4) | ((hblank & 0xf00) >> 8));
	d[5] = (UInt8)(h & 0xff);
	d[6] = (UInt8)(vblank & 0xff);
	d[7] = (UInt8)(((h & 0xf00) >> 4) | ((vblank & 0xf00) >> 8));
	d[8] = (UInt8)(hfront & 0xff);
	d[9] = (UInt8)(hsync & 0xff);
	d[10] = (UInt8)(((vfront & 0x0f) << 4) | (vsync & 0x0f));
	d[11] = (UInt8)(((hfront & 0x300) >> 2) | ((hsync & 0x300) >> 4) |
	                ((vfront & 0x30) >> 2) | ((vsync & 0x30) >> 4));
	d[12] = (UInt8)(xmm & 0xff);
	d[13] = (UInt8)(ymm & 0xff);
	d[14] = (UInt8)(((xmm & 0xf00) >> 4) | ((ymm & 0xf00) >> 8));
	d[17] = 0x18;

	edid[75] = 0xfd;
	edid[77] = 50;
	edid[78] = 85;
	edid[79] = 30;
	edid[80] = 120;
	edid[81] = 25;
	edid[82] = 0x01;
	edid[83] = '\n';
	for (i = 84; i < 90; i++)
		edid[i] = ' ';

	edid[93] = 0xfc;
	{
		static const char mon[13] = "ClassicMac\n  ";
		for (i = 0; i < 13; i++)
			edid[95 + i] = (UInt8)mon[i];
	}

	edid[111] = 0x10;

	for (i = 0; i < 127; i++)
		sum += edid[i];
	edid[127] = (UInt8)(256u - (sum & 0xffu));

	return noErr;
}

OSStatus
GraphicsCoreGetMode(VDPageInfo *pageInfo)
{
	Trace(GraphicsCoreGetMode);

	CHECK_OPEN( statusErr );
	
	pageInfo->csMode		= DepthToDepthMode(GLOBAL.depth);
	pageInfo->csPage		= GLOBAL.curPage;
	pageInfo->csBaseAddr	= GLOBAL.curBaseAddress;

	return noErr;
}

OSStatus
GraphicsCoreGetCurrentMode(VDSwitchInfoRec *switchInfo)
{
	Trace(GraphicsCoreGetCurrentMode);

	CHECK_OPEN( statusErr );
	
	//lprintf("GetCurrentMode\n");
	switchInfo->csMode		= DepthToDepthMode(GLOBAL.depth);
	switchInfo->csData		= GLOBAL.curMode + 1;
	switchInfo->csPage		= GLOBAL.curPage;
	switchInfo->csBaseAddr	= GLOBAL.curBaseAddress;

	return noErr;
}

/********************** Video mode *****************************/
						
OSStatus
GraphicsCoreGetModeTiming(VDTimingInfoRec *timingInfo)
{
	Trace(GraphicsCoreGetModeTiming);

	CHECK_OPEN( statusErr );

	if (timingInfo->csTimingMode < 1 || timingInfo->csTimingMode > GLOBAL.numModes )
		return paramErr;

	if (GLOBAL.hostResizeAvail && timingInfo->csTimingMode > GLOBAL.numBaseModes) {
		/* Dynamic (host-resize) modes: valid and safe, but hidden from the
		 * Monitors panel; flagged as the default while their switch is
		 * pending so a Display Manager re-probe prefers them. */
		timingInfo->csTimingFlags = (1 << kModeValid) | (1 << kModeSafe);
		if (GLOBAL.hostPendingMode == timingInfo->csTimingMode)
			timingInfo->csTimingFlags |= (1 << kModeDefault) | (1 << kModeShowNow);
		else
			timingInfo->csTimingFlags |= (1 << kModeShowNever);
	} else {
		timingInfo->csTimingFlags =
			(1 << kModeValid) | (1 << kModeDefault) | (1 <<kModeSafe);
	}
	/* Invalidate every other mode while switching, including a dynamic mode
	 * selected by a previous resize. Keeping that mode valid lets Display
	 * Manager reuse its saved preference and ignore the second window resize.
	 * SwitchMode clears hostPendingMode, restoring all normal timing flags. */
	if (GLOBAL.hostResizeAvail && GLOBAL.hostPendingMode != 0 &&
	    GLOBAL.hostPendingMode != timingInfo->csTimingMode)
		timingInfo->csTimingFlags = 0;

	timingInfo->csTimingFormat	= kDeclROMtables;
	timingInfo->csTimingData	= timingVESA_640x480_60hz;

	return noErr;
}


OSStatus
GraphicsCoreSetMode(VDPageInfo *pageInfo)
{
	UInt32 newDepth, newPage, pageCount;
	OSStatus err;

	Trace(GraphicsCoreSetMode);

	CHECK_OPEN(controlErr);

	newDepth = DepthModeToDepth(pageInfo->csMode);
	newPage = pageInfo->csPage;
	if (newDepth == 0)
		return paramErr;
	err = QemuVga_GetModePages(GLOBAL.curMode, newDepth, NULL, &pageCount);
	if (err != noErr)
		return err;

	lprintf("Requested depth=%d page=%d\n", newDepth, newPage);
	if (pageInfo->csPage >= pageCount)
		return paramErr;
	
	if (newDepth != GLOBAL.depth || newPage != GLOBAL.curPage) {
		err = QemuVga_SetMode(GLOBAL.curMode, newDepth, newPage);
		if (err != noErr)
			return err;
	}
	
	pageInfo->csBaseAddr = GLOBAL.curBaseAddress;
	lprintf("Returning BA: %lx\n", pageInfo->csBaseAddr);

	return noErr;
}			


OSStatus
GraphicsCoreSwitchMode(VDSwitchInfoRec *switchInfo)
{
	UInt32 newMode, newDepth, newPage, pageCount;
	OSStatus err;

	Trace(GraphicsCoreSwitchMode);

	CHECK_OPEN(controlErr);
	
	if (switchInfo->csData < 1 || switchInfo->csData > GLOBAL.numModes)
		return paramErr;
	newMode = switchInfo->csData - 1;
	newDepth = DepthModeToDepth(switchInfo->csMode);
	newPage = switchInfo->csPage;
	if (newDepth == 0)
		return paramErr;

	/* Validate against the requested resolution.  Using curMode here makes
	 * a combined resolution/depth switch depend on whichever mode happened
	 * to be active before the game launched. */
	err = QemuVga_GetModePages(newMode, newDepth, NULL, &pageCount);
	if (err != noErr)
		return err;

	if (newPage >= pageCount)
		return paramErr;

	if (newMode != GLOBAL.curMode || newDepth != GLOBAL.depth ||
	    newPage != GLOBAL.curPage) {
		err = QemuVga_SetMode(newMode, newDepth, newPage);
		if (err != noErr)
			return err;
	}
	switchInfo->csBaseAddr = GLOBAL.curBaseAddress;

	/* A pending host-resize mode has been applied (or the user switched to
	 * something else entirely): stop advertising it as preferred. */
	GLOBAL.hostPendingMode = 0;

	return noErr;
}

OSStatus
GraphicsCoreGetNextResolution(VDResolutionInfoRec *resInfo)
{
	UInt32 width, height;
	int id = resInfo->csPreviousDisplayModeID;

	Trace(GraphicsCoreGetNextResolution);

	CHECK_OPEN(statusErr);

	if (id == kDisplayModeIDFindFirstResolution)
		id = 0;
	else if (id == kDisplayModeIDCurrent)
		id = GLOBAL.curMode;
	id++;
	
	if (id == GLOBAL.numModes + 1) {
		resInfo->csDisplayModeID = kDisplayModeIDNoMoreResolutions;
		return noErr;
	}
	if (id < 1 || id > GLOBAL.numModes)
		return paramErr;
	
	if (QemuVga_GetModeInfo(id - 1, &width, &height))
		return paramErr;

	resInfo->csDisplayModeID	= id;
	resInfo->csHorizontalPixels	= width;
	resInfo->csVerticalLines	= height;
	resInfo->csRefreshRate		= 60;
	resInfo->csMaxDepthMode		= MaxDepthMode(); /* XXX Calculate if it fits ! */

	return noErr;
}

// Looks quite a bit hard-coded, isn't it ?
OSStatus
GraphicsCoreGetVideoParams(VDVideoParametersInfoRec *videoParams)
{
	UInt32 width, height, depth, rowBytes, pageCount;
	OSStatus err = noErr;
	
	Trace(GraphicsCoreGetVideoParams);

	CHECK_OPEN(statusErr);
 		
	if (videoParams->csDisplayModeID < 1 || videoParams->csDisplayModeID > GLOBAL.numModes)
		return paramErr;
	if (videoParams->csDepthMode < kDepthMode1 ||
	    videoParams->csDepthMode > MaxDepthMode())
		return paramErr;
	if (QemuVga_GetModeInfo(videoParams->csDisplayModeID - 1, &width, &height))
		return paramErr;
	
	depth = DepthModeToDepth(videoParams->csDepthMode);
	if (depth == 0)
		return paramErr;
	err = QemuVga_GetModePages(videoParams->csDisplayModeID - 1, depth,
									 NULL, &pageCount);
	if (err != noErr)
		return err;
	videoParams->csPageCount = pageCount;
	lprintf("Video Params says %d pages\n", pageCount);
	
	rowBytes = QemuVga_GetRowBytes(width, depth);
	(videoParams->csVPBlockPtr)->vpBaseOffset 		= 0;			// For us, it's always 0
	(videoParams->csVPBlockPtr)->vpBounds.top 		= 0;			// Always 0
	(videoParams->csVPBlockPtr)->vpBounds.left 		= 0;			// Always 0
	(videoParams->csVPBlockPtr)->vpVersion 			= 0;			// Always 0
	(videoParams->csVPBlockPtr)->vpPackType 		= 0;			// Always 0
	(videoParams->csVPBlockPtr)->vpPackSize 		= 0;			// Always 0
	(videoParams->csVPBlockPtr)->vpHRes 			= 0x00480000;	// Hard coded to 72 dpi
	(videoParams->csVPBlockPtr)->vpVRes 			= 0x00480000;	// Hard coded to 72 dpi
	(videoParams->csVPBlockPtr)->vpPlaneBytes 		= 0;			// Always 0
	(videoParams->csVPBlockPtr)->vpBounds.bottom	= height;
	(videoParams->csVPBlockPtr)->vpBounds.right		= width;
	(videoParams->csVPBlockPtr)->vpRowBytes			= rowBytes;

	switch (depth) {
	case 1:
	case 2:
	case 4:
		videoParams->csDeviceType 						= clutType;
		(videoParams->csVPBlockPtr)->vpPixelType 		= 0;
		(videoParams->csVPBlockPtr)->vpPixelSize 		= depth;
		(videoParams->csVPBlockPtr)->vpCmpCount 		= 1;
		(videoParams->csVPBlockPtr)->vpCmpSize 			= depth;
		(videoParams->csVPBlockPtr)->vpPlaneBytes 		= 0;
		break;
	case 8:
		videoParams->csDeviceType 						= clutType;
		(videoParams->csVPBlockPtr)->vpPixelType 		= 0;
		(videoParams->csVPBlockPtr)->vpPixelSize 		= 8;
		(videoParams->csVPBlockPtr)->vpCmpCount 		= 1;
		(videoParams->csVPBlockPtr)->vpCmpSize 			= 8;
		(videoParams->csVPBlockPtr)->vpPlaneBytes 		= 0;
		break;
	case 15:
	case 16:
		videoParams->csDeviceType 						= directType;
		(videoParams->csVPBlockPtr)->vpPixelType 		= 16;
		(videoParams->csVPBlockPtr)->vpPixelSize 		= 16;
		(videoParams->csVPBlockPtr)->vpCmpCount 		= 3;
		(videoParams->csVPBlockPtr)->vpCmpSize 			= 5;
		(videoParams->csVPBlockPtr)->vpPlaneBytes 		= 0;
		break;
	case 32:
		videoParams->csDeviceType 						= directType;
		(videoParams->csVPBlockPtr)->vpPixelType 		= 16;
		(videoParams->csVPBlockPtr)->vpPixelSize 		= 32;
		(videoParams->csVPBlockPtr)->vpCmpCount 		= 3;
		(videoParams->csVPBlockPtr)->vpCmpSize 			= 8;
		(videoParams->csVPBlockPtr)->vpPlaneBytes 		= 0;
		break;
	default:
		err = paramErr;
		break;
	}

	return err;
}
