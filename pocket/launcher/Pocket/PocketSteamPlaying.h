// Playing Brighter Shores with the lent session (PocketSteamSession.h): the bridge its Steam library reaches for the account
// and its tickets, and what happens when another device plays on the same account.
#import <Foundation/Foundation.h>
#import "PocketByName.h"
#import "PocketSteamClient.h"
#include "../../translation/libsteam_api/PocketSteamBridge.h"

NS_ASSUME_NONNULL_BEGIN

// The game's Steam library (translation/libsteam_api/Steam.c) finds it by name.
POCKET_BY_NAME const PocketSteamBridge *PocketSteamBridgeGet(void);
// Play Here, from the in-game settings: ends the game on the other device and plays here.
POCKET_BY_NAME void PocketSteamPlayHere(void);

// Another device took over while the game played here with client: asks the player.
FOUNDATION_EXPORT void PocketSteamTakenOver(PocketSteamClient *client);
// The words for it. app: the game that plays there (0: not known).
FOUNDATION_EXPORT NSString *const PocketElsewhereTitle, *const PocketStillElsewhereText;
FOUNDATION_EXPORT NSString *PocketElsewhereText(uint32_t app);

// For runs in the simulator, whose window takes no taps (tools/run_simulator.py): the answer to give about another device
// after PocketSimulatorAnswerDelay, "play-here" or "not-now" (nil: none), and a login's ticket asked for later.
static const NSTimeInterval PocketSimulatorAnswerDelay = 4;
FOUNDATION_EXPORT NSString *_Nullable PocketSimulatorElsewhereAnswer(void);
FOUNDATION_EXPORT void PocketSteamTestTicketLater(void);

NS_ASSUME_NONNULL_END
