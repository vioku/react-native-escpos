#include "HybridTscEncoder.hpp"
#include "EscposFfiHelper.hpp"

namespace margelo::nitro::vioku_reactnativeescpos {

std::shared_ptr<Promise<std::shared_ptr<ArrayBuffer>>>
HybridTscEncoder::encodeLabelJson(const std::string& json) {
  return Promise<std::shared_ptr<ArrayBuffer>>::async([json]() {
    return unwrapEscposResult(
        tsc_encode_label_json(reinterpret_cast<const uint8_t*>(json.data()), json.size()));
  });
}

} // namespace margelo::nitro::vioku_reactnativeescpos
