#include "win/core_abi_observer_command.hpp"

#include <initializer_list>
#include <iostream>
#include <string_view>
#include <vector>

namespace {

using superconnect::CoreAbiObserverCommandKind;

bool require(bool condition, std::string_view message) {
    if (!condition) std::cerr << message << '\n';
    return condition;
}

superconnect::CoreAbiObserverCommand parse(
    std::initializer_list<std::wstring_view> arguments
) {
    const std::vector<std::wstring_view> values(arguments);
    return superconnect::parse_core_abi_observer_command(values);
}

bool normal_command_tests() {
    bool valid = true;
    valid &= require(
        parse({}).kind == CoreAbiObserverCommandKind::normal,
        "empty command must preserve normal product startup"
    );
    valid &= require(
        parse({L"ordinary-argument"}).kind == CoreAbiObserverCommandKind::normal,
        "unrelated arguments must preserve normal product startup"
    );
    valid &= require(
        parse({L"--superconnect-core-abi-observe-v"}).kind
            == CoreAbiObserverCommandKind::normal,
        "truncated near-match must not enter the hidden namespace"
    );
    valid &= require(
        parse({L"superconnect-core-abi-observe-v1"}).kind
            == CoreAbiObserverCommandKind::normal,
        "missing double dash must not enter the hidden namespace"
    );
    return valid;
}

bool exact_command_tests() {
    const auto command = parse({
        L"--superconnect-core-abi-observe-v1",
        L"C:\\evidence\\standard.json",
    });
    return require(
               command.kind == CoreAbiObserverCommandKind::observe,
               "exact hidden command must be recognized"
           )
        && require(
               command.output == L"C:\\evidence\\standard.json",
               "exact hidden command must preserve the output path"
           );
}

bool malformed_command_tests() {
    constexpr auto flag = L"--superconnect-core-abi-observe-v1";
    bool valid = true;
    for (const auto& arguments : {
             std::vector<std::wstring_view>{flag},
             std::vector<std::wstring_view>{flag, L""},
             std::vector<std::wstring_view>{flag, L"out.json", L"extra"},
             std::vector<std::wstring_view>{L"extra", flag, L"out.json"},
             std::vector<std::wstring_view>{L"--superconnect-core-abi-observe-v1=out.json"},
             std::vector<std::wstring_view>{L"--superconnect-core-abi-observe-v1-extra"},
             std::vector<std::wstring_view>{flag, L"--superconnect-core-abi-observe-v1-extra"},
         }) {
        valid &= require(
            superconnect::parse_core_abi_observer_command(arguments).kind
                == CoreAbiObserverCommandKind::malformed,
            "exact hidden flag or prefix must fail closed when malformed"
        );
    }
    return valid;
}

}  // namespace

int main() {
    return normal_command_tests() && exact_command_tests() && malformed_command_tests()
        ? 0
        : 1;
}
