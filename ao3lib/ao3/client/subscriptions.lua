local _ = require("gettext")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template
local Parser = require("ao3lib.ao3.parser")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")
local Shared = require("ao3lib.ao3.client.shared")

local M = {}

local function subscriptionKey(kind, id, subscription_id)
    if subscription_id then return "delete/" .. subscription_id end
    return kind .. "/" .. id
end

function M:setSubscription(kind, target_id, subscription_id, expected_user, state)
    if kind ~= "Work" and kind ~= "Series" and kind ~= "User" then
        return { success = false, error = _("Invalid subscription type.") }
    end
    if
        (not subscription_id and not tostring(target_id):match("^%d+$"))
        or (subscription_id and not tostring(subscription_id):match("^%d+$"))
    then
        return { success = false, error = _("Invalid subscription ID.") }
    end

    local login_status, authenticity_token = Shared.authenticatedForm(
        self,
        _("User must be logged in to subscribe."),
        { expected_user = expected_user, state = state, action = subscriptionKey(kind, target_id, subscription_id) }
    )
    if not login_status.success then return login_status end

    local url
    local form

    if not subscription_id then
        url = T("%1/users/%2/subscriptions", Shared.getAO3URL(), login_status.username)

        form = {
            ["authenticity_token"] = authenticity_token,
            ["subscription[subscribable_id]"] = tostring(target_id),
            ["subscription[subscribable_type]"] = kind,
        }
    else
        url = T("%1/users/%2/subscriptions/%3", Shared.getAO3URL(), login_status.username, subscription_id)

        form = {
            ["authenticity_token"] = authenticity_token,
            ["_method"] = "delete",
        }
    end

    local headers = Session.getDefaultHeaders()
    headers["Content-Type"] = "application/x-www-form-urlencoded; charset=UTF-8"
    headers["Accept"] = "application/json, text/javascript, */*; q=0.01"
    headers["X-Requested-With"] = "XMLHttpRequest"
    headers["X-CSRF-Token"] = authenticity_token

    local result, response_text = Shared.postAccountForm(url, form, { headers = headers })

    if not result.success then return result end
    if result.status == 201 then
        local json = require("dkjson")
        local decoded, __, err = json.decode(response_text)

        if type(decoded) == "table" and (type(decoded.item_id) == "number" or type(decoded.item_id) == "string") then
            return {
                success = true,
                subscription_id = tostring(decoded.item_id),
            }
        end

        return {
            success = false,
            error = _(
                "AO3 returned an invalid subscription response. Please check the subscription before trying again."
            ),
        }
    end
    if subscription_id and result.status == 200 then
        local decoded = require("dkjson").decode(response_text)
        if type(decoded) == "table" and type(decoded.item_success_message) == "string" then
            return { success = true }
        end
        return {
            success = false,
            error = _(
                "AO3 returned an unexpected unsubscribe response. Please refresh subscriptions before trying again."
            ),
        }
    end

    return {
        success = false,
        error = T(_("Failed to update subscription. Status: %1"), result.status or _("unknown error")),
    }
end

-- Preserve the existing reader integration.
function M:setWorkSubscription(work_id, subscription_id, expected_user, state)
    return self:setSubscription("Work", work_id, subscription_id, expected_user, state)
end

function M:getSubscriptionTarget(kind, value)
    local parser = require("ao3lib.ao3.subscriptions")
    local path = parser.target(kind, value)
    if not path then return { success = false, error = _("Invalid subscription target.") } end
    -- The form identifies its owner. Verify that account at submission.
    local result, root, username = Http.getHTML(
        Session,
        Shared.getAO3URL() .. path,
        { listing = "subscription_form", require_login = true, identity = true }
    )
    if not result.success then return result end
    local target, token = parser.form(root, kind, kind ~= "User" and value or nil)
    if not target then
        return {
            success = false,
            error = _("AO3 did not return a subscription form. This account or item may not support subscriptions."),
        }
    end
    if username and username ~= target.username then
        return { success = false, error = _("The active AO3 account changed. Please reopen the menu.") }
    end
    target.form_state =
        Shared.formState(username, subscriptionKey(kind, target.target_id, target.subscription_id), token)
    target.success = true
    return target
end

function M:getSubscriptions(page_no, kind)
    local filters = { Work = "works", Series = "series", User = "users" }
    if kind and not filters[kind] then return { success = false, error = _("Invalid subscription filter.") } end
    local status = Shared.requireLogin(self:getSessionStatus(), _("Please sign in to view subscriptions."))
    if not status.success then return status end
    local page = math.max(1, math.floor(tonumber(page_no) or 1))
    local url = Shared.getAO3URL() .. "/users/" .. Shared.urlEncode(status.username) .. "/subscriptions?page=" .. page
    if kind then url = url .. "&type=" .. filters[kind] end
    local result, root = Http.getHTML(Session, url, { listing = "subscriptions", require_login = true })
    if not result.success then return result end
    return require("ao3lib.ao3.subscriptions").list(root, Parser.parseFromHTML, page)
        or {
            success = false,
            error = _("AO3 returned an unexpected subscriptions page. Please try again later."),
        }
end

-- Subscription lists include deleted items, which can still be unsubscribed.
function M:deleteSubscription(subscription_id)
    return self:setSubscription("Work", nil, subscription_id)
end

return M
