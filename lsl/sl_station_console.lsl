// Artemis SBS Interactive Bridge Station Console (Helm / Weapons / Engineering / Science / Comms)
// Setup:
//   1. Drop this script into a console prim (or chair+console linkset).
//   2. Set the prim's Description to: helm, weapons, engineering, science, comms, captmap, or data
//      (defaults to "helm" if blank).
//   3. Owner tip: Long-click (hold 1.5s) on the screen face to bind media to that exact mesh face!
//   4. Sitting on the console/chair auto-frames your camera onto the screen.

string HOST = "your-domain.duckdns.org";
string VNC_TOKEN = "CHANGE_ME_VNC_TOKEN";
string DEFAULT_STATION = "helm";
integer g_face = 4;

// Camera offset relative to prim when seated (adjust if your chair/console geometry differs)
vector CAM_POS_OFFSET = <-1.15, 0.0, 0.55>;
vector CAM_FOCUS_OFFSET = <0.0, 0.0, 0.45>;

float g_touch_start = 0.0;

integer station_port(string st)
{
    st = llToLower(llStringTrim(st, STRING_TRIM));
    if (st == "helm") return 6081;
    if (st == "weapons" || st == "weapon") return 6082;
    if (st == "engineering" || st == "engineer") return 6083;
    if (st == "science") return 6084;
    if (st == "comms") return 6085;
    if (st == "captmap" || st == "captain" || st == "map") return 6086;
    if (st == "data") return 6087;
    return 6081;
}

string active_station()
{
    string desc = llToLower(llStringTrim(llGetObjectDesc(), STRING_TRIM));
    if (desc == "helm" || desc == "weapons" || desc == "weapon" ||
        desc == "engineering" || desc == "engineer" || desc == "science" || desc == "comms" ||
        desc == "captmap" || desc == "captain" || desc == "map" || desc == "data")
    {
        return desc;
    }
    return DEFAULT_STATION;
}

apply_console_media()
{
    string st = active_station();
    integer port = station_port(st);
    string url = "http://" + HOST + ":" + (string)port + "/console.html?token=" + VNC_TOKEN;

    llClearPrimMedia(g_face);
    llSetTexture(TEXTURE_BLANK, g_face);
    llScaleTexture(1.0, 1.0, g_face);
    llOffsetTexture(0.0, 0.0, g_face);

    llSetPrimMediaParams(g_face, [
        PRIM_MEDIA_HOME_URL, url,
        PRIM_MEDIA_CURRENT_URL, url,
        PRIM_MEDIA_WIDTH_PIXELS, 1024,
        PRIM_MEDIA_HEIGHT_PIXELS, 768,
        PRIM_MEDIA_AUTO_PLAY, TRUE,
        PRIM_MEDIA_AUTO_SCALE, TRUE,
        PRIM_MEDIA_FIRST_CLICK_INTERACT, TRUE,
        PRIM_MEDIA_CONTROLS, PRIM_MEDIA_CONTROLS_MINI,
        PRIM_MEDIA_PERMS_INTERACT, PRIM_MEDIA_PERM_ANYONE,
        PRIM_MEDIA_PERMS_CONTROL, PRIM_MEDIA_PERM_NONE
    ]);

    llOwnerSay("Configured [" + st + "] station on face " + (string)g_face + " -> " + url);
}

frame_seated_camera()
{
    rotation rot = llGetRot();
    vector pos = llGetPos();
    llSetCameraParams([
        CAMERA_ACTIVE, TRUE,
        CAMERA_FOCUS_LOCKED, TRUE,
        CAMERA_POSITION_LOCKED, TRUE,
        CAMERA_POSITION, pos + (CAM_POS_OFFSET * rot),
        CAMERA_FOCUS, pos + (CAM_FOCUS_OFFSET * rot)
    ]);
}

default
{
    state_entry()
    {
        llSitTarget(<-0.65, 0.0, 0.1>, ZERO_ROTATION);
        apply_console_media();
    }

    on_rez(integer start_param)
    {
        apply_console_media();
    }

    changed(integer change)
    {
        if (change & CHANGED_LINK)
        {
            key av = llAvatarOnSitTarget();
            if (av != NULL_KEY)
            {
                llRequestPermissions(av, PERMISSION_CONTROL_CAMERA);
            }
        }
    }

    run_time_permissions(integer perm)
    {
        if (perm & PERMISSION_CONTROL_CAMERA)
        {
            frame_seated_camera();
        }
    }

    touch_start(integer num)
    {
        if (llDetectedKey(0) == llGetOwner())
        {
            g_touch_start = llGetTime();
        }
    }

    touch_end(integer num)
    {
        if (llDetectedKey(0) != llGetOwner()) return;
        if ((llGetTime() - g_touch_start) >= 1.5)
        {
            integer touched_face = llDetectedTouchFace(0);
            if (touched_face >= 0)
            {
                llClearPrimMedia(g_face);
                g_face = touched_face;
                apply_console_media();
            }
        }
    }
}
