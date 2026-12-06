using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using InterviewAssistant.Services;

namespace InterviewAssistant.Windows;

public enum MockInterviewPerspective { Interviewer, Candidate }

public partial class MockInterviewOptionsWindow : Window
{
    public MockInterviewOptionsWindow()
    {
        InitializeComponent();
        if (!LocalizationManager.Instance.IsChinese)
        {
            TitleText.Text = "Choose Interview Mode";
            DescriptionText.Text = "Choose the role you want to play in this mock interview.";
            InterviewerTitle.Text = "Interviewer Perspective";
            InterviewerDescription.Text = "Ask interview questions and evaluate the candidate's answers.";
            CandidateTitle.Text = "Candidate Perspective";
            CandidateDescription.Text = "Answer realistic interview questions and practice your communication.";
        }
    }

    public MockInterviewPerspective Perspective { get; private set; } = MockInterviewPerspective.Candidate;

    protected override void OnContentRendered(EventArgs e)
    {
        base.OnContentRendered(e);
        var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
        BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(190)) { EasingFunction = ease });
        if (DialogSurface.RenderTransform is ScaleTransform scale)
        {
            scale.BeginAnimation(ScaleTransform.ScaleXProperty, new DoubleAnimation(0.96, 1, TimeSpan.FromMilliseconds(210)) { EasingFunction = ease });
            scale.BeginAnimation(ScaleTransform.ScaleYProperty, new DoubleAnimation(0.96, 1, TimeSpan.FromMilliseconds(210)) { EasingFunction = ease });
        }
    }

    private void Interviewer_Click(object sender, RoutedEventArgs e) { Perspective = MockInterviewPerspective.Interviewer; DialogResult = true; }
    private void Candidate_Click(object sender, RoutedEventArgs e) { Perspective = MockInterviewPerspective.Candidate; DialogResult = true; }
    private void Cancel_Click(object sender, RoutedEventArgs e) => DialogResult = false;
    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e) { if (e.ChangedButton == MouseButton.Left) DragMove(); }
}
