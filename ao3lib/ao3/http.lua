local T = require("ffi/util").template
local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local Limit = require("ao3lib.ao3.rate_limit")
local M = {}

local function failure(status, headers, message)
    return {
        success = false,
        status = status,
        response_headers = headers or {},
        error = message,
        retry_later = status == nil or status == 429 or status >= 500,
    }
end

local function statusError(status)
    if status == 503 then
        return _("AO3 is temporarily unavailable or under maintenance (HTTP 503). Please try again later.")
    end
    if status and status >= 500 then
        return T(_("AO3 is temporarily unavailable (HTTP %1). Please try again later."), status)
    end
    return T(_("AO3 request failed (HTTP %1)."), status or _("unknown"))
end

local function unavailablePage(body)
    -- Inspect the document title, not story content that might mention downtime.
    body = body:lower()
    local title = body:match("<title[^>]*>(.-)</title%s*>") or ""
    if title:match("|%s*archive of our own%s*$") and (body:find('id%s*=%s*"main"') or body:find("id%s*=%s*'main'")) then
        return false
    end
    return title:find("maintenance", 1, true)
        or title:find("unavailable", 1, true)
        or title:find("down for", 1, true)
        or title:find("just a moment", 1, true)
        or title:find("access denied", 1, true)
        or title:find("too many requests", 1, true)
end

-- GET redirects are bounded. Mutating requests retain their redirect response
-- for the caller to interpret, and are never replayed after a network failure.
function M.request(request, handler, retries)
    local https = require("ssl.https")
    local socketutil = require("socketutil")
    local url = require("socket.url")
    local target = request.url
    local method = request.method or "GET"
    local attempts = method == "GET" and not request.stream and math.max(1, math.min(retries or 1, 3)) or 1
    for redirect = 0, 5 do
        local external_image = request.image_origin and target:match("^https?://([^/]+)") ~= request.image_origin
        local result, chunks, prefix, rotated
        for attempt = 1, attempts do
            local blocked = Limit.blocked()
            if blocked then return blocked end
            chunks, prefix = {}, ""
            local received, sink_error = 0, nil
            request.headers = request.headers or handler.getDefaultHeaders()
            request.headers.Cookie = handler:getCookies(request.cookies, target)
            local function sink(chunk)
                if not chunk then return 1 end
                if #prefix < 4096 then prefix = prefix .. chunk:sub(1, 4096 - #prefix) end
                if request.stream then return request.sink(chunk) end
                received = received + #chunk
                if received > 32 * 1024 * 1024 then
                    sink_error = _("AO3 response exceeds the 32 MiB limit.")
                    return nil, sink_error
                end
                chunks[#chunks + 1] = chunk
                return 1
            end
            local started = logger.isDebug() and require("socket").gettime()
            local ok, response, status, headers = pcall(function()
                socketutil:set_timeout(
                    request.download_timeout and 120 or socketutil.FILE_BLOCK_TIMEOUT,
                    request.download_timeout and 300 or socketutil.FILE_TOTAL_TIMEOUT
                )
                return https.request({
                    url = target,
                    method = method,
                    headers = request.headers,
                    sink = sink,
                    source = request.source,
                    redirect = false,
                    protocol = "tlsv1_3",
                    options = "all",
                })
            end)
            -- Restore socket defaults on success, failure, and Lua exceptions.
            socketutil:reset_timeout()
            headers = type(headers) == "table" and headers or {}
            local network_error = ok and status or response
            status = tonumber(status)
            if started then
                local elapsed = require("socket").gettime() - started
                local endpoint = target:gsub("[?#].*", ""):gsub("^(https?://)[^/]*@", "%1"):gsub("%c", "")
                local outcome = ok and response == 1 and status or "failed"
                logger.dbg(
                    string.format(
                        "%s %s -> %s (attempt %d, redirects %d, %.0f ms)",
                        method,
                        endpoint,
                        tostring(outcome),
                        attempt,
                        redirect,
                        elapsed * 1000
                    )
                )
            end
            if not ok or response ~= 1 or not status then
                local reason = type(network_error) == "string" and network_error:lower() or ""
                local timed_out = reason:find("timeout", 1, true) or reason == "wantread" or reason == "wantwrite"
                local message
                if sink_error then
                    message = sink_error
                elseif timed_out then
                    message = T(_("The AO3 request timed out (%1). Please try again later."), reason)
                elseif reason == "closed" then
                    message = _("The connection to AO3 was closed before the response completed.")
                elseif type(network_error) == "string" and network_error ~= "" then
                    message = T(_("The AO3 request failed: %1"), network_error:sub(1, 300))
                else
                    message = _("Could not connect to AO3. Please check your connection and try again.")
                end
                result = failure(nil, headers, message)
                if attempt == attempts then return result end
            else
                rotated = handler:setCookies(headers, target)
                if not external_image and (status == 401 or status == 403) and handler.invalidateStatus then
                    handler.invalidateStatus()
                end
                result = { status = status, response_headers = headers, response = response }
                break
            end
        end
        local status, headers = result.status, result.response_headers
        local is_redirect = status == 301 or status == 302 or status == 303 or status == 307 or status == 308
        if is_redirect and method == "GET" then
            if type(headers.location) ~= "string" or headers.location == "" then
                return failure(status, headers, _("AO3 returned a redirect without a destination."))
            end
            if redirect == 5 then
                return failure(status, headers, _("AO3 redirected too many times. Please try again later."))
            end
            target = url.absolute(target, headers.location)
            if not target or not target:match("^https?://") then
                return failure(status, headers, _("AO3 returned an invalid redirect."))
            end
            -- Streaming downloads may already contain redirect-page bytes.
            if request.stream then request.reset_sink() end
        elseif (status >= 200 and status < 300) or (is_redirect and method ~= "GET") then
            local assembling = logger.isPerformance() and not request.stream and logger.nowMs()
            local body = request.stream and prefix or table.concat(chunks)
            local assembled = assembling and logger.nowMs()
            local unavailable_page = status >= 200 and status < 300 and unavailablePage(body)
            if assembling then
                logger.perf(
                    "response: bytes=%d chunks=%d assemble_ms=%.2f validate_ms=%.2f",
                    #body,
                    #chunks,
                    assembled - assembling,
                    logger.nowMs() - assembled
                )
            end
            if unavailable_page then
                local unavailable = failure(
                    status,
                    headers,
                    _("AO3 returned a maintenance or access-check page. Please try again later.")
                )
                unavailable.retry_later = true
                return unavailable
            end
            if rotated and request.html and redirect == 0 and status == 200 and handler.confirmRotation then
                handler.confirmRotation(body)
            end
            if status < 300 and not external_image then Limit.success() end
            -- Buffered callers can use the validated body directly.
            if not request.sink then
                result.success = true
                return result, body
            end
            if not request.stream then
                local ok, err = request.sink(body)
                if not ok then return failure(status, headers, tostring(err or _("Could not read AO3 response."))) end
                request.sink(nil)
            end
            result.success = true
            return result
        else
            if status == 429 and not external_image then return Limit.received(headers) end
            return failure(status, headers, statusError(status))
        end
    end
end

local function encodeField(str)
    if str then
        str = str:gsub("([^%w%-%.%_%~])", function(c)
            if c == " " then return "+" end
            return string.format("%%%02X", string.byte(c))
        end)
    end
    return str
end

local function encodeForm(params)
    local form_parts = {}
    for key, value in pairs(params) do
        table.insert(form_parts, encodeField(key) .. "=" .. encodeField(value))
    end
    return table.concat(form_parts, "&")
end

function M.get(handler, url, options, html)
    options = options or {}
    return M.request({
        url = url,
        method = "GET",
        headers = options.headers,
        cookies = options.cookies,
        html = html,
    }, handler)
end

function M.getHTML(handler, url, options)
    local result, body = M.get(handler, url, options, true)
    if not result.success then return result end
    local started = logger.isPerformance() and logger.nowMs()
    -- Reduced listings omit <body>. Detect expiry before trimming it so a
    -- cached account never turns a login page into an empty history.
    if handler.invalidateStatus and body:match([=[<body%s[^>]-class%s*=%s*["'][^"']*logged%-out]=]) then
        handler.invalidateStatus()
        if options and options.require_login then
            return { success = false, auth_required = true, error = _("Please log in to continue.") }
        end
    end
    local listing = options and options.listing
    local sections = listing and require("ao3lib.ao3.listing_html")
    local reduced, reason, tag_count, attributes_checked
    if sections then
        reduced, reason, tag_count, attributes_checked = sections.extract(body, listing)
    end
    -- Identity always comes from the original navigation, never a link
    -- inside the reduced form. Include this work in selection timing.
    local username
    if options and options.identity then username = require("ao3lib.ao3.user_parser").parseIdentity(body) end
    local input = reduced or body
    local parsing = started and logger.nowMs()
    local root, fast
    if reduced then
        root, fast = sections.parse(input, attributes_checked)
        if tag_count and tag_count > 0 then root.compact_tags = true end
    else
        root = require("htmlparser").parse(input)
    end
    if started then
        logger.perf(
            "html: bytes=%d parse_ms=%.2f parsed_bytes=%d select_ms=%.2f mode=%s fast=%s fallback=%s compact_tags=%d",
            #body,
            logger.nowMs() - parsing,
            #input,
            parsing - started,
            reduced and listing or listing and "fallback" or "full",
            tostring(fast or false),
            reason or "none",
            tag_count or 0
        )
    end
    return result, root, username
end

function M.postForm(handler, url, parameters, options)
    options = options or {}
    local form = encodeForm(parameters)
    local headers = options.headers or handler.getDefaultHeaders()
    headers["Content-Type"] = headers["Content-Type"] or "application/x-www-form-urlencoded"
    headers["Content-Length"] = tostring(#form)
    return M.request({
        url = url,
        method = "POST",
        headers = headers,
        cookies = options.cookies,
        source = require("ltn12").source.string(form),
    }, handler)
end

return M
