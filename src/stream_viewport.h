/**
 * @file src/stream_viewport.h
 * @brief Compatibility policy for the opt-in authenticated viewport pointer extension.
 */
#pragma once

#include "compat/viewport_pointer.h"

#include <cstdint>
#include <string_view>

namespace stream::viewport {
  /**
   * @brief Enable monitor-local pointer input only after explicit authenticated client agreement.
   * @param crop_enabled Whether this host provides cropped capture.
   * @param control_protocol Negotiated control protocol number.
   * @param authenticated_v2 Whether authenticated control encryption v2 was enabled.
   * @param client_version Exact viewport pointer SDP value, empty when absent.
   * @return Whether this connection may use the extension.
   */
  inline bool negotiate(bool crop_enabled, int control_protocol, bool authenticated_v2, std::string_view client_version) {
    return crop_enabled && control_protocol == 13 && authenticated_v2 && client_version == "1";
  }

  /**
   * @brief Keep ordinary inputs compatible while rejecting unagreed or unauthenticated viewport packets.
   * @param negotiated Whether this connection completed viewport negotiation.
   * @param authenticated_v2 Whether this input arrived through authenticated v2 control.
   * @param magic Host-order input packet identifier.
   * @return Whether the packet may reach the validated input queue.
   */
  inline bool accepts_input(bool negotiated, bool authenticated_v2, std::uint32_t magic) {
    return magic != SS_VIEWPORT_POINTER_MAGIC || (negotiated && authenticated_v2);
  }
}  // namespace stream::viewport
