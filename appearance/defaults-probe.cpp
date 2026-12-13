// Build-only helper. Reuses upstream code verbatim; no shell, display or user data.
#include "theme/builtin_palettes.h"
#include "ui/palette.h"
#include <nlohmann/json.hpp>
#include <format>
#include <iostream>

int main() {
  using namespace noctalia::theme;
  const auto* builtin=findBuiltinPalette("Noctalia");
  if (!builtin) return 1;
  const auto generated=expandBuiltinPalette(*builtin);
  nlohmann::json result;
  for (const auto& [mode,tokens]: {std::pair{"dark",&generated.dark},std::pair{"light",&generated.light}}) {
    auto& data=result[mode];
    for (const auto& role:kColorRoleTokens)
      data["colors"][role.token]=std::format("#{:06x}",tokens->at(std::string(role.token))&0xffffffU);
    data["status"]["success"]=std::format("#{:06x}",tokens->at("terminal_normal_green")&0xffffffU);
    data["status"]["warning"]=std::format("#{:06x}",tokens->at("terminal_normal_yellow")&0xffffffU);
  }
  std::cout<<result.dump()<<'\n';
}
