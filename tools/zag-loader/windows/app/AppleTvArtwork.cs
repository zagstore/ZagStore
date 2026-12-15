using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace ZagLoader;

// Generated from the macOS DeviceIllustration Apple TV Canvas, not the toolbar glyph.
internal static class AppleTvArtwork
{
    internal static FrameworkElement Create(string model)
    {
        string name = model switch
        {
            "AppleTV1,1" => "AppleTV1_1",
            "AppleTV2,1" => "AppleTV2_1",
            "AppleTV3,1" => "AppleTV3_1",
            "AppleTV3,2" => "AppleTV3_2",
            "AppleTV5,3" => "AppleTV5_3",
            "AppleTV6,2" => "AppleTV6_2",
            "AppleTV11,1" => "AppleTV11_1",
            "AppleTV14,1" => "AppleTV14_1",
            "AppleTV18,1" => "AppleTV18_1",
            _ => "Unknown"
        };
        var image = new Image { Width = 42, Height = 54, Stretch = Stretch.Uniform,
            Margin = new Thickness(0,0,12,0), VerticalAlignment = VerticalAlignment.Center,
            Source = new BitmapImage(new Uri("pack://application:,,,/AppleTVArtwork/"+name+".png")) };
        RenderOptions.SetBitmapScalingMode(image,BitmapScalingMode.HighQuality);
        return image;
    }
}
