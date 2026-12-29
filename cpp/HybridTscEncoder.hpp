#pragma once

#include "HybridTscEncoderSpec.hpp"

namespace margelo::nitro::vioku_reactnativeescpos {

class HybridTscEncoder final : public HybridTscEncoderSpec {
public:
  HybridTscEncoder() : HybridObject(TAG) {}

  std::shared_ptr<Promise<std::shared_ptr<ArrayBuffer>>>
  encodeLabelJson(const std::string& json) override;
};

} // namespace margelo::nitro::vioku_reactnativeescpos
