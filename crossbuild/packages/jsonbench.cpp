// 同一输入重复解析，不计文件读取时间。
#include <chrono>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <charconv>
#ifdef SONIC
#include <sonic/sonic.h>
#else
#include <simdjson.h>
#endif

int main(int argc, char **argv) {
    if (argc < 2 || argc > 3) {
        std::cerr << "usage: " << argv[0] << " FILE [REPEAT]\n";
        return 2;
    }
    unsigned count = 1;
    if (argc == 3) {
        std::string arg(argv[2]);
        auto end = arg.data() + arg.size();
        auto n = std::from_chars(arg.data(), end, count);
        if (n.ec != std::errc() || n.ptr != end || !count) return 2;
    }
    std::ifstream file(argv[1], std::ios::binary);
    if (!file) return 2;
    std::string input(std::istreambuf_iterator<char>(file), {});
#ifndef SONIC
    simdjson::dom::parser parser;
    simdjson::padded_string data(input);
#endif
    auto start = std::chrono::steady_clock::now();
    for (unsigned i = 0; i < count; ++i) {
#ifdef SONIC
        sonic_json::Document doc;
        doc.Parse(input);
        if (doc.HasParseError()) return 1;
#else
        if (parser.parse(data).error()) return 1;
#endif
    }
    std::chrono::duration<double> elapsed = std::chrono::steady_clock::now() - start;
    std::cout << input.size() << " bytes x " << count << " in " << elapsed.count() << " s\n";
}
