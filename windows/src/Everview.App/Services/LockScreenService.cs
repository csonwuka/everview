using Windows.Storage;
using Windows.System.UserProfile;

namespace Everview.App;

/// <summary>
/// EXPERIMENTAL: sets the Windows lock screen picture.
/// Windows has official APIs for this, but they may refuse apps installed outside the Microsoft Store,
/// and they only show if the lock screen is set to "Picture" (not Windows Spotlight).
/// Milestone 1 checks which of the two works on a real PC.
/// </summary>
public static class LockScreenService
{
    /// <summary>Tries both APIs and returns a short description of what happened.</summary>
    public static async Task<string> TrySetAsync(string imagePath)
    {
        var file = await StorageFile.GetFileFromPathAsync(imagePath);

        // 1. The newer API. Returns false (rather than failing) when the app isn't allowed.
        try
        {
            if (UserProfilePersonalizationSettings.IsSupported())
            {
                bool ok = await UserProfilePersonalizationSettings.Current.TrySetLockScreenImageAsync(file);
                if (ok) return "Lock screen set (personalization API).";
                Log.Write("TrySetLockScreenImageAsync returned false");
            }
            else
            {
                Log.Write("UserProfilePersonalizationSettings is not supported here");
            }
        }
        catch (Exception error)
        {
            Log.Write("Personalization API failed: " + error);
        }

        // 2. The older LockScreen API.
        try
        {
            await LockScreen.SetImageFileAsync(file);
            return "Lock screen set (LockScreen API).";
        }
        catch (Exception error)
        {
            Log.Write("LockScreen API failed: " + error);
            return "Windows didn't allow Everview to change the lock screen: " + error.Message;
        }
    }
}
