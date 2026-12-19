using System.Text.Json;
using Microsoft.Web.WebView2.Core;

namespace Klever;

// Commands from the tab context menu and tab groups. A group is just a shared id on neighbouring
// tabs; its name, colour and folded state belong to the UI options.
sealed partial class Browser
{
    Tab? frozen;
    bool menuOpen;

    void TabMenu(string action, JsonElement arg)
    {
        switch (action)
        {
            case "duplicate":
                if (Find(arg) is Tab source)
                {
                    NewTab(source.Url);
                    var copy = tabs[^1];
                    copy.Group = source.Group;
                    tabs.Remove(copy); tabs.Insert(tabs.IndexOf(source) + 1, copy);
                    Sync(); Dirty();
                }
                break;
            case "reloadTab":
                if (Find(arg)?.View?.CoreWebView2 is { } page) page.Reload();
                break;
            case "keepTab":
                if (Find(arg) is Tab kept) { kept.Keep = !kept.Keep; Sync(); }
                break;
            case "closeOthers":
                if (Find(arg) is Tab only)
                {
                    SelectTab(only);
                    foreach (var t in tabs.Where(t => t != only).ToArray()) CloseTab(t);
                }
                break;
            case "closeRight":
                if (Find(arg) is Tab edge)
                    foreach (var t in tabs.Skip(tabs.IndexOf(edge) + 1).ToArray()) CloseTab(t);
                break;
            case "group":
                if (Find(arg[0]) is Tab member) Join(member, arg[1].GetString() ?? "");
                break;
            case "groupNewTab":
            {
                string id = arg.GetString() ?? "";
                NewTab();
                Join(tabs[^1], id);
                break;
            }
            case "groupUngroup":
                foreach (var t in tabs.Where(t => t.Group == arg.GetString())) t.Group = "";
                Sync(); Dirty();
                break;
            case "groupClose":
                foreach (var t in tabs.Where(t => t.Group == arg.GetString()).ToArray()) CloseTab(t);
                break;
            case "moveMany":
                if (Find(arg[1]) is Tab target)
                {
                    var moving = arg[0].EnumerateArray().Select(Find).OfType<Tab>().Where(t => t != target).Distinct().ToList();
                    if (moving.Count == 0) break;
                    // Same rule as one tab: moving right lands after the target, moving left before it.
                    bool right = tabs.IndexOf(moving[0]) < tabs.IndexOf(target);
                    foreach (var t in moving) { tabs.Remove(t); t.Group = target.Group; }
                    tabs.InsertRange(tabs.IndexOf(target) + (right ? 1 : 0), moving);
                    Sync(); Dirty();
                }
                break;
            case "groupMany":
                foreach (var t in arg[0].EnumerateArray().Select(Find).OfType<Tab>().ToArray()) Join(t, arg[1].GetString() ?? "");
                break;
            case "closeMany":
                foreach (var t in arg.EnumerateArray().Select(Find).OfType<Tab>().ToArray()) CloseTab(t);
                break;
            case "freeze": Freeze(); break;
            case "frozenShown":
                if (menuOpen && frozen == selected && frozen.View is { } still) still.Hide();
                break;
            case "thaw": Thaw(); break;
        }
    }

    // Keep every group in one piece: a tab joins at the end of its group, a tab that leaves
    // goes right after the group it left.
    void Join(Tab t, string group)
    {
        int index = tabs.IndexOf(t);
        string old = t.Group;
        t.Group = group;
        tabs.Remove(t);
        string anchor = group != "" ? group : old;
        int last = anchor == "" ? -1 : tabs.FindLastIndex(x => x.Group == anchor);
        tabs.Insert(last >= 0 ? last + 1 : Math.Min(index, tabs.Count), t);
        Sync(); Dirty();
    }

    // A site is a separate window above the shell, so a menu drawn by the shell would be hidden
    // under it. While a menu is open the shell shows a still picture of the page instead.
    async void Freeze()
    {
        menuOpen = true;
        frozen = selected;
        if (full || selected.View?.CoreWebView2 is not { } page || !selected.View.Visible) { Send(new { frozen = "" }); return; }
        using var image = new MemoryStream();
        try { await page.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Jpeg, image); }
        catch (Exception e) when (e is InvalidOperationException or System.Runtime.InteropServices.COMException) { Send(new { frozen = "" }); return; }
        if (!menuOpen || exiting || frozen != selected) return;
        Send(new { frozen = Convert.ToBase64String(image.ToArray()) });
    }

    void Thaw()
    {
        menuOpen = false;
        if (frozen != null && frozen == selected && frozen.View is { } view && !view.IsDisposed && !view.Visible)
        {
            Place();
            view.Show(); view.BringToFront(); cover?.BringToFront();
        }
        frozen = null;
    }
}
