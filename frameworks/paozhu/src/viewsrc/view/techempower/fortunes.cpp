
#include "types/arena_json.h"

#include<iostream>
#include <cstdio>
#include <string>
#include <sstream>
#include <map> 
#include <vector>
#include <ctime>
#include <array>
#include <sys/stat.h>
#include <cstdlib>
#include "request.h"
#include "datetime.h"
#include "cookie.h"
#include "urlcode.h"
#include "loadviewso.h"
#include "viewso_param.h"
#include "http_so_common_api.h"
#include "viewsrc.h"
//This file create by paozhu
namespace http {

namespace view {
	namespace techempower{
		void fortunes(std::string &out, std::vector<http::fortune_view> &rows)
		{
   out.reserve(out.size() + rows.size() * 140 + 256); 
		out += "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>Fortunes</title></head>\n<body><table><tr><th>id</th><th>message</th></tr>\n";

    for (const auto &r : rows) {

		out += "<tr><td>";
 out += std::to_string(r.id); 
		out += "</td>\n<td>";
 http::html_escape(out, r.message); 
		out += "</td></tr>";

    }

		out += "</table></body></html>\n";

		}

		}
	}
}
