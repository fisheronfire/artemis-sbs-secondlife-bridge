// Artemis DMX -> Second Life Bridge Lighting & FX Receiver
// Linkset prim names (case-insensitive):
//   Lights:   ambient_light, ambient_strip, alert_light, alert_strip
//   Hazards:  spark_emitter (>=20% dmg & hits), smoke_emitter (>=40% dmg), fire_emitter (>=60% dmg)
//   Shields:  shield_front, shield_rear
// Optional: drop a hit/explosion sound into the root prim's inventory for hull impacts.

string SHARED_TOKEN = "CHANGE_ME_BRIDGE_TOKEN";
string REGISTER_URL = "http://your-domain.duckdns.org:8890/register";
float LIGHT_RADIUS = 12.0;
float LIGHT_FALLOFF = 0.75;
float MAX_GLOW = 0.25;

string g_url = "";
key g_url_req = NULL_KEY;
key g_reg_req = NULL_KEY;

list g_ambient_lights;
list g_ambient_strips;
list g_alert_lights;
list g_alert_strips;
list g_spark_emitters;
list g_smoke_emitters;
list g_fire_emitters;
list g_shield_front;
list g_shield_rear;

vector g_amb = <0.0, 0.0, 0.0>;
vector g_alt = <0.0, 0.0, 0.0>;
integer g_damage = 0;
integer g_shield = 0;
integer g_strobe_ticks = 0;
integer g_fx_tick = 0;

scan_links()
{
    g_ambient_lights = [];
    g_ambient_strips = [];
    g_alert_lights = [];
    g_alert_strips = [];
    g_spark_emitters = [];
    g_smoke_emitters = [];
    g_fire_emitters = [];
    g_shield_front = [];
    g_shield_rear = [];

    integer count = llGetNumberOfPrims();
    integer start = 1;
    if (count == 1) start = 0;

    integer i;
    for (i = start; i <= count; ++i)
    {
        if (count > 1 && i == 0) jump continue_scan;
        string name = llToLower(llStringTrim(llGetLinkName(i), STRING_TRIM));
        if (name == "ambient_light") g_ambient_lights += [i];
        else if (name == "ambient_strip") g_ambient_strips += [i];
        else if (name == "alert_light") g_alert_lights += [i];
        else if (name == "alert_strip") g_alert_strips += [i];
        else if (name == "spark_emitter") g_spark_emitters += [i];
        else if (name == "smoke_emitter") g_smoke_emitters += [i];
        else if (name == "fire_emitter") g_fire_emitters += [i];
        else if (name == "shield_front") g_shield_front += [i];
        else if (name == "shield_rear") g_shield_rear += [i];
        @continue_scan;
    }
}

request_url()
{
    if (g_url != "")
    {
        llReleaseURL(g_url);
        g_url = "";
    }
    g_url_req = llRequestSecureURL();
}

float clamp01(float v)
{
    if (v < 0.0) return 0.0;
    if (v > 1.0) return 1.0;
    return v;
}

float max3(float a, float b, float c)
{
    float m = a;
    if (b > m) m = b;
    if (c > m) m = c;
    return m;
}

list build_group_params(list links, vector color, float intensity, integer with_point_light)
{
    list out = [];
    integer lit = (intensity > 0.01);
    integer n = llGetListLength(links);
    integer i;
    for (i = 0; i < n; ++i)
    {
        integer link = llList2Integer(links, i);
        out += [
            PRIM_LINK_TARGET, link,
            PRIM_COLOR, ALL_SIDES, color, 1.0,
            PRIM_GLOW, ALL_SIDES, intensity * MAX_GLOW,
            PRIM_FULLBRIGHT, ALL_SIDES, lit
        ];
        if (with_point_light)
        {
            out += [PRIM_POINT_LIGHT, lit, color, intensity, LIGHT_RADIUS, LIGHT_FALLOFF];
        }
    }
    return out;
}

set_particles_all(list links, list rules)
{
    integer n = llGetListLength(links);
    integer i;
    for (i = 0; i < n; ++i)
    {
        llLinkParticleSystem(llList2Integer(links, i), rules);
    }
}

burst_sparks(list links)
{
    if (llGetListLength(links) == 0) return;
    list rules = [
        PSYS_PART_FLAGS, PSYS_PART_INTERP_COLOR_MASK | PSYS_PART_INTERP_SCALE_MASK | PSYS_PART_EMISSIVE_MASK | PSYS_PART_FOLLOW_VELOCITY_MASK,
        PSYS_SRC_PATTERN, PSYS_SRC_PATTERN_EXPLODE,
        PSYS_PART_START_COLOR, <1.0, 0.95, 0.6>,
        PSYS_PART_END_COLOR, <1.0, 0.35, 0.05>,
        PSYS_PART_START_ALPHA, 1.0,
        PSYS_PART_END_ALPHA, 0.0,
        PSYS_PART_START_SCALE, <0.05, 0.22, 0.0>,
        PSYS_PART_END_SCALE, <0.035, 0.05, 0.0>,
        PSYS_PART_MAX_AGE, 0.65,
        PSYS_SRC_MAX_AGE, 0.25,
        PSYS_SRC_ACCEL, <0.0, 0.0, -4.5>,
        PSYS_SRC_BURST_RATE, 0.04,
        PSYS_SRC_BURST_PART_COUNT, 14,
        PSYS_SRC_BURST_RADIUS, 0.05,
        PSYS_SRC_BURST_SPEED_MIN, 1.2,
        PSYS_SRC_BURST_SPEED_MAX, 3.2
    ];
    integer idx = (integer)llFrand((float)llGetListLength(links));
    llLinkParticleSystem(llList2Integer(links, idx), rules);
}

apply_damage_fx(integer dmg)
{
    if (dmg < 20)
    {
        set_particles_all(g_spark_emitters, []);
    }
    if (dmg >= 40)
    {
        integer count = 6;
        float start_alpha = 0.88;
        vector end_scale = <2.5, 2.5, 0.0>;
        if (dmg >= 60)
        {
            count = 10;
            start_alpha = 0.95;
            end_scale = <3.2, 3.2, 0.0>;
        }
        set_particles_all(g_smoke_emitters, [
            PSYS_PART_FLAGS, PSYS_PART_INTERP_COLOR_MASK | PSYS_PART_INTERP_SCALE_MASK,
            PSYS_SRC_PATTERN, PSYS_SRC_PATTERN_ANGLE_CONE,
            PSYS_PART_START_COLOR, <0.25, 0.25, 0.27>,
            PSYS_PART_END_COLOR, <0.07, 0.07, 0.08>,
            PSYS_PART_START_ALPHA, start_alpha,
            PSYS_PART_END_ALPHA, 0.10,
            PSYS_PART_START_SCALE, <0.6, 0.6, 0.0>,
            PSYS_PART_END_SCALE, end_scale,
            PSYS_PART_MAX_AGE, 5.0,
            PSYS_SRC_ACCEL, <0.0, 0.0, 0.16>,
            PSYS_SRC_BURST_RATE, 0.06,
            PSYS_SRC_BURST_PART_COUNT, count,
            PSYS_SRC_BURST_RADIUS, 0.15,
            PSYS_SRC_BURST_SPEED_MIN, 0.08,
            PSYS_SRC_BURST_SPEED_MAX, 0.28,
            PSYS_SRC_ANGLE_BEGIN, 0.0,
            PSYS_SRC_ANGLE_END, 0.55
        ]);
    }
    else
    {
        set_particles_all(g_smoke_emitters, []);
    }

    if (dmg >= 60)
    {
        set_particles_all(g_fire_emitters, [
            PSYS_PART_FLAGS, PSYS_PART_INTERP_COLOR_MASK | PSYS_PART_INTERP_SCALE_MASK | PSYS_PART_EMISSIVE_MASK,
            PSYS_SRC_PATTERN, PSYS_SRC_PATTERN_ANGLE_CONE,
            PSYS_PART_START_COLOR, <1.0, 0.75, 0.15>,
            PSYS_PART_END_COLOR, <0.9, 0.1, 0.0>,
            PSYS_PART_START_ALPHA, 0.9,
            PSYS_PART_END_ALPHA, 0.0,
            PSYS_PART_START_SCALE, <0.28, 0.45, 0.0>,
            PSYS_PART_END_SCALE, <0.08, 0.12, 0.0>,
            PSYS_PART_MAX_AGE, 0.85,
            PSYS_SRC_ACCEL, <0.0, 0.0, 0.8>,
            PSYS_SRC_BURST_RATE, 0.06,
            PSYS_SRC_BURST_PART_COUNT, 4,
            PSYS_SRC_BURST_RADIUS, 0.08,
            PSYS_SRC_BURST_SPEED_MIN, 0.2,
            PSYS_SRC_BURST_SPEED_MAX, 0.65,
            PSYS_SRC_ANGLE_BEGIN, 0.0,
            PSYS_SRC_ANGLE_END, 0.3
        ]);
    }
    else
    {
        set_particles_all(g_fire_emitters, []);
        list off_params = build_group_params(g_fire_emitters, <0.0, 0.0, 0.0>, 0.0, TRUE);
        if (llGetListLength(off_params) > 0) llSetLinkPrimitiveParamsFast(LINK_SET, off_params);
    }
}

list build_shield_params(integer sh)
{
    vector f_col = <0.05, 0.08, 0.12>;
    vector r_col = <0.05, 0.08, 0.12>;
    float f_int = 0.0;
    float r_int = 0.0;

    if (sh >= 64)
    {
        f_col = <0.0, 0.65, 1.0>; f_int = 0.8;
        r_col = <0.0, 0.65, 1.0>; r_int = 0.8;
    }
    if (sh == 128) { f_col = <1.0, 0.25, 0.0>; f_int = 1.0; }
    else if (sh == 192) { r_col = <1.0, 0.25, 0.0>; r_int = 1.0; }
    else if (sh >= 250)
    {
        f_col = <1.0, 0.0, 0.0>; f_int = 1.0;
        r_col = <1.0, 0.0, 0.0>; r_int = 1.0;
    }

    return build_group_params(g_shield_front, f_col, f_int, FALSE)
         + build_group_params(g_shield_rear, r_col, r_int, FALSE);
}

render_lights(vector amb, vector alt)
{
    float amb_int = max3(amb.x, amb.y, amb.z);
    float alt_int = max3(alt.x, alt.y, alt.z);
    list params = build_group_params(g_ambient_lights, amb, amb_int, TRUE)
                + build_group_params(g_ambient_strips, amb, amb_int, FALSE)
                + build_group_params(g_alert_lights, alt, alt_int, TRUE)
                + build_group_params(g_alert_strips, alt, alt_int, FALSE)
                + build_shield_params(g_shield);
    if (llGetListLength(params) > 0)
    {
        llSetLinkPrimitiveParamsFast(LINK_SET, params);
    }
}

sync_timer()
{
    if (g_strobe_ticks > 0) llSetTimerEvent(0.08);
    else if (g_damage >= 20) llSetTimerEvent(0.35);
    else llSetTimerEvent(0.0);
}

default
{
    state_entry()
    {
        scan_links();
        apply_damage_fx(0);
        request_url();
    }

    on_rez(integer start_param)
    {
        scan_links();
        apply_damage_fx(0);
        request_url();
    }

    changed(integer change)
    {
        if (change & CHANGED_LINK) scan_links();
        if (change & (CHANGED_REGION | CHANGED_REGION_START | CHANGED_TELEPORT)) request_url();
    }

    http_response(key req_id, integer status, list meta, string body)
    {
        if (req_id == g_reg_req)
        {
            if (status == 200) llOwnerSay("Auto-registered bridge URL with Proxmox.");
            else llOwnerSay("Auto-register returned HTTP " + (string)status + " (manual URL printed above still works).");
        }
    }

    http_request(key id, string method, string body)
    {
        if (id == g_url_req)
        {
            if (method == URL_REQUEST_GRANTED)
            {
                g_url = body;
                llOwnerSay("Artemis bridge URL: " + g_url);
                if (REGISTER_URL != "")
                {
                    string target = REGISTER_URL;
                    if (SHARED_TOKEN != "") target += "?token=" + llEscapeURL(SHARED_TOKEN);
                    g_reg_req = llHTTPRequest(target, [HTTP_METHOD, "POST", HTTP_MIMETYPE, "text/plain;charset=utf-8"], g_url);
                }
            }
            else if (method == URL_REQUEST_DENIED)
            {
                llOwnerSay("Artemis bridge URL denied: " + body);
            }
            return;
        }

        if (SHARED_TOKEN != "" && llGetHTTPHeader(id, "x-query-string") != ("token=" + SHARED_TOKEN))
        {
            llHTTPResponse(id, 403, "Forbidden");
            return;
        }

        if (method != "POST")
        {
            llHTTPResponse(id, 405, "Method Not Allowed");
            return;
        }

        list parts = llParseString2List(llStringTrim(body, STRING_TRIM), [","], []);
        integer n = llGetListLength(parts);
        if (n != 6 && n != 9)
        {
            llHTTPResponse(id, 400, "Expected 6 or 9 CSV values");
            return;
        }

        g_amb = <
            clamp01((float)llList2String(parts, 0) / 255.0),
            clamp01((float)llList2String(parts, 1) / 255.0),
            clamp01((float)llList2String(parts, 2) / 255.0)
        >;
        g_alt = <
            clamp01((float)llList2String(parts, 3) / 255.0),
            clamp01((float)llList2String(parts, 4) / 255.0),
            clamp01((float)llList2String(parts, 5) / 255.0)
        >;

        if (n == 9)
        {
            integer new_dmg = (integer)llList2String(parts, 6);
            integer impact = (integer)llList2String(parts, 7);
            g_shield = (integer)llList2String(parts, 8);

            if (new_dmg != g_damage)
            {
                g_damage = new_dmg;
                apply_damage_fx(g_damage);
            }

            if (impact >= 200)
            {
                g_strobe_ticks = 4;
                burst_sparks(g_spark_emitters);
                if (llGetInventoryNumber(INVENTORY_SOUND) > 0)
                {
                    llTriggerSound(llGetInventoryName(INVENTORY_SOUND, 0), 1.0);
                }
            }
            else if (impact >= 100)
            {
                g_strobe_ticks = 2;
            }
            sync_timer();
        }

        if (g_strobe_ticks == 0)
        {
            render_lights(g_amb, g_alt);
        }
        llHTTPResponse(id, 200, "OK");
    }

    timer()
    {
        if (g_strobe_ticks > 0)
        {
            --g_strobe_ticks;
            if (g_strobe_ticks % 2 == 1) render_lights(<1.0, 0.95, 0.85>, <1.0, 0.4, 0.1>);
            else render_lights(g_amb, g_alt);
            if (g_strobe_ticks == 0) sync_timer();
            return;
        }

        ++g_fx_tick;
        if (g_damage >= 20 && (g_fx_tick % 6 == 0))
        {
            burst_sparks(g_spark_emitters);
        }
        if (g_damage >= 60 && llGetListLength(g_fire_emitters) > 0)
        {
            float flick = 0.55 + llFrand(0.45);
            list fp = build_group_params(g_fire_emitters, <1.0, 0.38, 0.05>, flick, TRUE);
            llSetLinkPrimitiveParamsFast(LINK_SET, fp);
        }
    }
}
