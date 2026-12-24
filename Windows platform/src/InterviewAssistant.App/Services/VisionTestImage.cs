using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;

namespace InterviewAssistant.Services;

/// <summary>
/// Builds a small, unambiguous image (the digit 7 on a plain white background) for the
/// Settings › API Configuration vision test. It is generated in memory so the test does
/// not depend on a shipped asset, the user's screen or network access.
/// </summary>
public static class VisionTestImage
{
    public const string ExpectedDigit = "7";

    public static byte[] CreatePng()
    {
        using var bitmap = new Bitmap(160, 120, PixelFormat.Format32bppArgb);
        using (var graphics = Graphics.FromImage(bitmap))
        {
            graphics.Clear(Color.White);
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            graphics.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAliasGridFit;
            using var font = new Font("Segoe UI", 76, FontStyle.Bold, GraphicsUnit.Pixel);
            using var format = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
            graphics.DrawString(ExpectedDigit, font, Brushes.Black, new RectangleF(0, 0, bitmap.Width, bitmap.Height), format);
        }
        using var stream = new MemoryStream();
        bitmap.Save(stream, ImageFormat.Png);
        return stream.ToArray();
    }
}
