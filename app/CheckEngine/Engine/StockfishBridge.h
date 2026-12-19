#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs Stockfish's own UCI loop on a background thread. Commands go in with
/// -send:, and every line Stockfish prints comes back through the handler
/// (on Stockfish's thread). There is one engine per app.
@interface StockfishEngine : NSObject
@property (class, readonly) StockfishEngine *shared;
- (void)startInDirectory:(NSString *)directory lineHandler:(void (^)(NSString *line))handler;
- (void)send:(NSString *)command;
@end

NS_ASSUME_NONNULL_END
