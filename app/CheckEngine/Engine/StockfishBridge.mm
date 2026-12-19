#import "StockfishBridge.h"

#include <condition_variable>
#include <deque>
#include <functional>
#include <iostream>
#include <memory>
#include <mutex>
#include <streambuf>
#include <string>
#include <thread>
#include <unistd.h>

#include "../Stockfish/attacks.h"
#include "../Stockfish/misc.h"
#include "../Stockfish/position.h"
#include "../Stockfish/tune.h"
#include "../Stockfish/uci.h"

namespace {

// Stockfish reads commands with std::getline(std::cin, ...). This buffer blocks
// until the app sends a line.
class CommandBuffer: public std::streambuf {
    std::mutex              m;
    std::condition_variable cv;
    std::deque<char>        pending;
    char                    current = 0;

   public:
    void push(const std::string& line) {
        {
            std::lock_guard<std::mutex> lock(m);
            pending.insert(pending.end(), line.begin(), line.end());
            pending.push_back('\n');
        }
        cv.notify_one();
    }

   protected:
    int_type underflow() override {
        std::unique_lock<std::mutex> lock(m);
        cv.wait(lock, [&] { return !pending.empty(); });
        current = pending.front();
        pending.pop_front();
        setg(&current, &current, &current + 1);
        return traits_type::to_int_type(current);
    }
};

// Stockfish writes to std::cout. This buffer cuts the output into lines.
class LineBuffer: public std::streambuf {
    std::string line;

   public:
    std::function<void(const std::string&)> onLine;

   protected:
    int_type overflow(int_type c) override {
        if (c == traits_type::eof())
            return traits_type::not_eof(c);
        if (c == '\n')
        {
            if (onLine)
                onLine(line);
            line.clear();
        }
        else
            line.push_back(char(c));
        return c;
    }
};

CommandBuffer  commands;
LineBuffer     output;
std::once_flag started;

}  // namespace

@implementation StockfishEngine

+ (StockfishEngine *)shared {
    static StockfishEngine* engine;
    static dispatch_once_t  once;
    dispatch_once(&once, ^{ engine = [StockfishEngine new]; });
    return engine;
}

- (void)startInDirectory:(NSString*)directory lineHandler:(void (^)(NSString* line))handler {
    void (^h)(NSString*) = [handler copy];
    output.onLine = [h](const std::string& s) {
        NSString* line = [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding];
        if (line)
            h(line);
    };
    std::string dir = directory.UTF8String;
    std::call_once(started, [dir] {
        // The net is looked up by name in the working directory: the app bundle.
        chdir(dir.c_str());
        std::cin.rdbuf(&commands);
        std::cout.rdbuf(&output);
        std::thread([] {
            using namespace Stockfish;
            Attacks::init();
            Position::init();
            static char  name[] = "stockfish";
            static char* argv[] = {name, nullptr};
            auto         uci    = std::make_unique<UCIEngine>(CommandLine(1, argv));
            Tune::init(uci->engine_options());
            uci->loop();
        }).detach();
    });
}

- (void)send:(NSString*)command {
    commands.push(std::string(command.UTF8String));
}

@end
