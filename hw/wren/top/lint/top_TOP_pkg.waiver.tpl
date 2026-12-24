# Copyright lowRISC contributors (OpenTitan project).
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# waiver file for top_${top}_pkg

waive -rules {LINE_LENGTH} -location {top_${top}_pkg.sv} -regexp {Line length of [0-9]+ exceeds 100 character limit} \
      -comment "top_${top}_pkg is auto-generated and adhering to the line length limit is not always feasible for auto-generated code"
